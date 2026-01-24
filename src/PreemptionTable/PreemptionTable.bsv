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
    Vector#(num_entries, Reg#(PreemptionTableState)) states <- replicateM(mkReg(Draining));
    
    // Track which FIFO each port should read from
    Reg#(Vector#(num_resources, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read[2] <- mkCReg(2, replicate(tagged Invalid));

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

    function find_output_candidate(maybe_req);
        if (isValid(maybe_req)) begin 
            let {x, y, id} = maybe_req.Valid;
            let loc = idToStorageLocation(id);
            return storage.notEmpty(loc);
        end else begin 
            return False;
        end
    endfunction

    (* preempts = "handle_output, handle_request" *)
    rule handle_output if (initialized &&& cc % 3 == 2 &&& findIndex(find_output_candidate, active_read[0]) matches tagged Valid .i);
        let t <- get_time();
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Sending output", t, i));
        let dbg_loc = idToStorageLocation(tpl_3(active_read[0][i].Valid));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: The location is %0d", t, dbg_loc));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: The state is %s", t, fshow(states[dbg_loc])));

        let {x, y, id} = active_read[0][i].Valid;
        let loc = idToStorageLocation(id);
        
        let next = storage.first(loc);
        storage.deq(loc);

        if (next matches tagged Tag_ChannelMessage .msg) begin
            from_preempt_send.fifof.enq(DataWithTarget {data: msg, x: x, y: y});
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", t, i, loc, fshow(next)));
        end else begin 
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Next would be %s, so we invalidate the active read", t, i, fshow(next)));
            let new_active_read = active_read[0];
            new_active_read[i] = tagged Invalid;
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


// ----------------------------------------------------------------
// "Fabric" test configuration (keep as small as possible)
//
// Constraints from the tests:
// - Need IO id 0 (storage loc 0)
// - Need MU id 1 (storage loc = 2*MAX_STREAM_IDS_PER_TYPE + 1)
// - Need depth >= 2 to buffer DATA + DIVIDER simultaneously
// - Need resource/port space big enough for the original fabric port mapping:
//   locationToLinear(4,3) == 18  => num_resources >= 19
// ----------------------------------------------------------------
typedef 6  FABRIC_NUM_ENTRIES;       // >= (2*MAX_STREAM_IDS_PER_TYPE + 1) + 1 = 6 when MAX_STREAM_IDS_PER_TYPE=2
typedef 5  FABRIC_DEPTH;             // buffer at least {DATA, DIVIDER}
typedef 19 FABRIC_NUM_RESOURCES;     // ports 0..18
typedef 2  MAX_STREAM_IDS_PER_TYPE;  // allow id 0 and id 1 per compute type

function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else if (x_val == 1) begin
        // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
        return 3 + y_val;
    end else if (x_val == 2) begin
        // Meta: y=0->7, y=1->8, y=2->9, y=3->10
        return 7 + y_val;
    end else if (x_val == 3) begin
        // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
        return 11 + y_val;
    end else begin // x_val == 4
        // PMU: y=0->15, y=1->16, y=2->17, y=3->18
        return 15 + y_val;
    end
endfunction

function UInt#(TLog#(FABRIC_NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        ComputeType_CU: return max_per_type;
        ComputeType_MU: return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(FABRIC_NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = (loc < max_per_type) ? ComputeType_IO :
                     (loc < 2 * max_per_type) ? ComputeType_CU :
                     (loc < 3 * max_per_type) ? ComputeType_MU :
                     (loc < 4 * max_per_type) ? ComputeType_MMU : ComputeType_PMU;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type : 4 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

module mkPreemptionTable2(PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES));
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) p_table <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p_table;
endmodule

// Test case matching the exact trace from the log
module mkPreemptionTableFabricTest(Empty);
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) preemption_table <- mkPreemptionTable2;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq
            // Wait for initialization
            await(preemption_table.is_initialized());
            
            // Test 1: Request for IO, id 0 from port (0, 1) -> port 0
            // locationToLinear(0, 1) = 1 - 1 = 0
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            noAction();
            
            // Test 2: Request from (2,0) for MU id 1 -> port 7 (matches the original trace)
            // locationToLinear(2, 0) = 7 + 0 = 7
            // idToStorageLocation(MU,id=1) = 2*MAX_STREAM_IDS_PER_TYPE + 1 = 5
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 2: Request from (2,0) for MU id 1 -> port 7 -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0}, x: 2, y: 0 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== ALL TESTS PASSED ==="));
            $finish(0);
        endseq
    );
endmodule

module mkPreemptionTableMultipleReadsTest(Empty);
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) preemption_table <- mkPreemptionTable2;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq
            // Wait for initialization
            await(preemption_table.is_initialized());
            
            // Test 1: Request for IO, id 0 from port (0, 1) -> port 0
            // locationToLinear(0, 1) = 1 - 1 = 0
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            noAction();
            
            // Test 2: Request from (2, 0) for MU id 1 -> port 7
            // locationToLinear(2, 0) = 7 + 0 = 7
            // idToStorageLocation for MU id 1 = 2 * MAX_STREAM_IDS_PER_TYPE + 1
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 2: Request from (2,0) for MU id 1 -> port 7 -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0}, x: 2, y: 0 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction


            // Test 3: Send another request for IO, id 0 from (0, 1) -> port 0
            // A Tag_Request on the network side should be forwardable while Draining.
            // IMPORTANT: `from_preempt_recv.fifof.first()` is blocking, so we must `await(notEmpty)` first.
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 3: Inject Tag_Request for IO id 0 -> should be forwarded ==="));
            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0}, id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, ctr: 1});
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 3 PASSED: Got Tag_Request"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 3 FAILED: Expected Tag_Request but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction
            
            // Test 4: Send some data and a divider for IO, id 0 from (0, 1) -> port 0
            // This should NOT be forwarded until the divider returns (slot is Storing after DATA).
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 4: Inject Tag_Data for IO id 0 -> should NOT be forwarded yet (Storing) ==="));
            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, ctr: 2});
            repeat (10) noAction();
            action
                if (from_preempt_recv.fifof.notEmpty()) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 4 FAILED: Expected no output while Storing, but got: ", fshow(from_preempt_recv.fifof.first())));
                    $finish(1);
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 4 PASSED: No output while Storing"));
                end
            endaction

            // Test 5: Send a scheduler request while still Storing (it should wait), then return DIVIDER.
            // Once DIVIDER arrives, the slot becomes Draining again and we should see DATA then DIVIDER.
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 5: While Storing, issue request; then inject divider -> expect DATA then DIVIDER ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });

            into_preempt_send.fifof.enq(ChannelMessage {
                body: tagged Tag_Divider,
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
                ctr: 3
            });

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Data .data) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 1 PASSED: Got Tag_Data"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 1 FAILED: Expected Tag_Data but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 2 PASSED: Got Tag_Divider"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 6: Inject Tag_Request for IO id 0 -> should be forwarded ==="));
            into_preempt_send.fifof.enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0}, 
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, 
                pid: 0}, 
                ctr: 4
            });

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 3 PASSED: Got Tag_Request"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 3 FAILED: Expected Tag_Request but got: ", fshow(response.data.body)));
                    $finish(1);
                end
            endaction 

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== ALL TESTS PASSED ==="));
            $finish(0);
        endseq
    );
endmodule