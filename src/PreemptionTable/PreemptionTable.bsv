import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Parameters::*;
import StmtFSM::*;
import Types::*;
import RegFileOfFIFOs::*;
import ConcurrentRegFileOfFIFOs::*;
import FIFONto1::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Connectable::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;
import DReg::*;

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
    interface RecvCommit#(SchedulerToPreemptionWithDest) preempt_request_fwd;
    interface SendCommit#(Maybe#(DataWithTarget)) from_preempt_maybe;
    interface SendCommit#(DataWithTarget) from_preempt;
    interface RecvCommit#(ChannelMessageBits) into_preempt;
    method Bool is_initialized();
    method Bool did_something();
    method Bool request_queue_empty();
endinterface

typedef union tagged {
    ChannelMessageBits Tag_ChannelMessage;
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
    RecvCommitToFIFOF#(SchedulerToPreemptionWithDest) preempt_request_fwd_recv <- mkRecvCommitToFIFOF;
    Array#(Reg#(Maybe#(DataWithTarget))) fwd_bypass <- mkCReg(2, tagged Invalid);
    FIFOFToSendCommit#(DataWithTarget) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessageBits) into_preempt_recv <- mkRecvCommitToFIFOF;

    // CReg-based storage enabling concurrent enq (port 1) + deq (port 0)
    RegFileOfFIFOs#(num_entries, depth, StorageType) storage <- mkConcurrentRegFileOfFIFOs();
    
    // State is per storage *entry* (GlobalPortID slot), not per resource.
    Reg#(Vector#(num_entries, PreemptionTableState)) states <- mkReg(replicate(Draining));
    
    // Track which FIFO each port should read from
    Reg#(Vector#(num_resources, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read[2] <- mkCReg(2, replicate(tagged Invalid));
    Reg#(UInt#(TLog#(num_resources))) next_output_index <- mkWire;

    // Activity tracking: True in any cycle where a handler rule fires
    Reg#(Bool) did_something_dreg <- mkDReg(False);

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
        StorageType tag_divider_msg = tagged Tag_ChannelMessage pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: gp_id,
            ctr: 0  
        });
        storage.enq(idx, tag_divider_msg);
        if (init_idx + 1 == fromInteger(valueOf(num_entries))) begin
            initialized <= True;
            // (optional) leave init_phase_enq True; initialized gates everything anyway
            init_idx <= init_idx + 1;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    // handle_input: enqueue from into_preempt channel (storage.enq @ CReg port 1)
    rule handle_input if (initialized); 
        did_something_dreg <= True;
        let in = into_preempt_recv.fifof.first();
        ChannelMessage in_cm = unpack(in);
        let loc = idToStorageLocation(in_cm.id);


        // We may enqueue if: 
        // (1) We have a data element and the state is storing 
        // (2) We have a Request element and the state is draining

        if (storage.notFull(loc)) begin 
            case (in_cm.body) matches 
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
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL ERROR: [CC: ", t, "] PreemptionTable: Port ", loc, ": Got request but not in draining state: ", fshow(in)));
                        $fatal(-1);
                    end 
                end
                tagged Tag_Terminate .rq: begin 
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL: Preemption Table got Tag_Terminate on its main bus. This should not happen."));
                    if (states[loc] == Draining) begin 
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got cancel, enqueued to storage", t, loc));
                        into_preempt_recv.fifof.deq();
                    end else begin 
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL ERROR: [CC: ", t, "] PreemptionTable: Port ", loc, ": Got cancel but not in draining state: ", fshow(in)));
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
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: Stored message to FIFO ", loc, ", msg: ", fshow(in)));
                    end
                end 
            endcase
        end else begin 
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: Port ", loc, ": Storage full, cannot enqueue: ", fshow(in)));
        end 
    endrule

    // ----------------------------------------------------------------
    // handle_startreading – Tag_StartReading from preempt_request channel
    // No storage access — can fire concurrently with handle_input & handle_output
    // ----------------------------------------------------------------
    rule handle_startreading if (initialized); 
        did_something_dreg <= True;
        let req = preempt_request_recv.fifof.first();
        let storage_loc = idToStorageLocation(get_scheduler_to_preemption_global_port_id(req));
        let active_read_loc = locationToLinear(req.Tag_StartReading.x, req.Tag_StartReading.y);

        if (req matches tagged Tag_StartReading .sr &&& states[storage_loc] == Draining &&& active_read[1][active_read_loc] matches tagged Invalid) begin
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: Handling request from port ", active_read_loc, " for ", fshow(req)));        

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Request received while in draining state. It is now active", t, active_read_loc));
            preempt_request_recv.fifof.deq();
            let new_active_read = active_read[1];
            new_active_read[active_read_loc] = tagged Valid tuple3(sr.x, sr.y, sr.request_id);
            active_read[1] <= new_active_read;
        end else begin 
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: StartReading received while NOT in draining state or while old read is NOT done yet. It has to wait. Active read is: ", t, active_read_loc, fshow(active_read[1][active_read_loc])));
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] StartReading is: ", t, fshow(req)));
        end 
    endrule 

    // ----------------------------------------------------------------
    // handle_fwd_bypass – drain the bypass register to from_preempt_send
    // ----------------------------------------------------------------
    (* descending_urgency = "handle_fwd_bypass, handle_output" *)
    rule handle_fwd_bypass if (initialized &&& fwd_bypass[0] matches tagged Valid .data &&& from_preempt_send.fifof.notFull());
        from_preempt_send.fifof.enq(data);
        fwd_bypass[0] <= tagged Invalid;
    endrule

    // ----------------------------------------------------------------
    // handle_request_fwd – Tag_Request/Tag_Terminate from preempt_request_fwd channel
    // Bypasses storage entirely; writes directly to fwd_bypass register.
    // ----------------------------------------------------------------
    rule handle_request_fwd if (initialized &&& fwd_bypass[1] matches tagged Invalid);
        let req = preempt_request_fwd_recv.fifof.first();
        let stp = req.stp;
        let dest_x = req.dest_x;
        let dest_y = req.dest_y;

        case (stp) matches
            tagged Tag_Request .rq: begin
                preempt_request_fwd_recv.fifof.deq();
                fwd_bypass[1] <= tagged Valid DataWithTarget {
                    data: pack(ChannelMessage {
                        body: tagged Tag_Request ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                        id: rq.request_id,
                        ctr: 0
                    }),
                    x: dest_x, y: dest_y
                };
            end
            tagged Tag_Terminate .rq: begin
                preempt_request_fwd_recv.fifof.deq();
                fwd_bypass[1] <= tagged Valid DataWithTarget {
                    data: pack(ChannelMessage {
                        body: tagged Tag_Terminate ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                        id: rq.request_id,
                        ctr: 0
                    }),
                    x: dest_x, y: dest_y
                };
            end
            default: begin
                preempt_request_fwd_recv.fifof.deq();
            end
        endcase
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

    // handle_output: dequeue from storage (storage.deq @ CReg port 0)
    // Fires concurrently with handle_input/handle_request_fwd (different CReg ports).
    (* descending_urgency = "handle_output, handle_startreading" *)
    rule handle_output if (initialized &&& from_preempt_send.fifof.notFull());
        did_something_dreg <= True;
        let t <- get_time();
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Sending output", t, next_output_index));
        let dbg_loc = idToStorageLocation(tpl_3(active_read[0][next_output_index].Valid));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: The location is %0d", t, dbg_loc));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: The state is ", fshow(states[dbg_loc])));

        let {x, y, id} = active_read[0][next_output_index].Valid;
        let loc = idToStorageLocation(id);
        
        let next = storage.first(loc);
        storage.deq(loc);

        if (next matches tagged Tag_ChannelMessage .msg) begin
            from_preempt_send.fifof.enq(DataWithTarget {data: msg, x: x, y: y});
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: Port ", next_output_index, ": Sent message from FIFO ", loc, ", Message: ", fshow(next)));
        end else begin 
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: ", t, "] PreemptionTable: Port ", next_output_index, ": Next would be ", fshow(next), ", so we invalidate the active read"));
            let new_active_read = active_read[0];
            new_active_read[next_output_index] = tagged Invalid;
            active_read[0] <= new_active_read;
        end 
    endrule

    method Bool is_initialized();
        return initialized;
    endmethod

    method Bool did_something();
        return did_something_dreg;
    endmethod

    method Bool request_queue_empty();
        return !preempt_request_recv.fifof.notEmpty;
    endmethod

    interface RecvCommit preempt_request = preempt_request_recv.recv;
    interface RecvCommit preempt_request_fwd = preempt_request_fwd_recv.recv;
    interface SendCommit from_preempt_maybe = from_preempt_send.send_maybe;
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
    interface Vector#(num_ports, RecvCommit#(SchedulerToPreemptionWithDest)) preempt_request_fwd;
    interface Vector#(num_ports, SendCommit#(Maybe#(DataWithTarget))) from_preempt_maybe;
    interface Vector#(num_ports, SendCommit#(DataWithTarget)) from_preempt;
    interface Vector#(num_ports, RecvCommit#(ChannelMessageBits)) into_preempt;
    method Bool is_initialized();
    method Bool did_something();
    method Bool all_request_queues_empty();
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
    function get_preempt_request_fwd(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.preempt_request_fwd;
    endfunction
    function get_from_preempt_maybe(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.from_preempt_maybe;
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
    function Bool get_did_something(PreemptionTable_IFC#(num_entries, depth, num_resources) x);
        return x.did_something();
    endfunction
    function Bool get_request_queue_empty(PreemptionTable_IFC#(num_entries, depth, num_resources) x);
        return x.request_queue_empty();
    endfunction

    interface preempt_request = map(get_preempt_request, preemption_tables);
    interface preempt_request_fwd = map(get_preempt_request_fwd, preemption_tables);
    interface from_preempt_maybe = map(get_from_preempt_maybe, preemption_tables);
    interface from_preempt = map(get_from_preempt, preemption_tables);
    interface into_preempt = map(get_into_preempt, preemption_tables);
    
    method Bool is_initialized();
        Vector#(num_ports, Bool) not_initialized_vec = map(is_not_initialized, preemption_tables);
        function Bool is_false(Bool x) = !x;
        return all(is_false, not_initialized_vec);
    endmethod

    method Bool did_something();
        return any(get_did_something, preemption_tables);
    endmethod

    method Bool all_request_queues_empty();
        return all(get_request_queue_empty, preemption_tables);
    endmethod
endmodule