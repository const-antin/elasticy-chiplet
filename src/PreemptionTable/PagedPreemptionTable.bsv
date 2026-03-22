import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Parameters::*;
import StmtFSM::*;
import Types::*;
import PagedRegFileOfFIFOs::*;
import ConcurrentPagedRegFileOfFIFOs::*;
import FIFONto1::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Connectable::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;
import PreemptionTable::*;   // for StorageType, PreemptionTableState
import DReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PREEMPTIONTABLE
    `define DEBUG_PT_DISPLAY(args) $display args
`else
    `define DEBUG_PT_DISPLAY(args) if (False) $display args
`endif

// ============================================================================
// PagedPreemptionTable_IFC
//
// Same ports as PreemptionTable_IFC but parameterised for paged storage.
// `depth` is gone – the total capacity is total_pages * page_size, shared
// across all num_entries logical FIFOs.
//
//   num_entries  – number of logical FIFOs (one per GlobalPortID slot)
//   total_pages  – number of pages in the shared pool
//   page_size    – elements per page
//   num_resources – number of downstream resources (for active-read tracking)
// ============================================================================
interface PagedPreemptionTable_IFC#(
    numeric type num_entries,
    numeric type total_pages,
    numeric type page_size,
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

// ============================================================================
// PagedMultiPortPreemptionTable_IFC
// ============================================================================
interface PagedMultiPortPreemptionTable_IFC#(
    numeric type num_entries,
    numeric type total_pages,
    numeric type page_size,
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

// ============================================================================
// mkPagedPreemptionTable
//
// Same protocol as mkPreemptionTable (tag_divider initialisation,
// Draining/Storing FSM, cc%3 scheduling, active_read tracking) but
// backed by PagedRegFileOfFIFOs with directly specified pool size.
// ============================================================================
module mkPagedPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, total_pages),
        Add#(c__, 1, page_size),
        // PagedRegFileOfFIFOs provisos
        Add#(d__, TLog#(total_pages), TLog#(TMul#(total_pages, page_size))),   // PageID extends to SlotAddr
        Add#(e__, TLog#(TAdd#(page_size, 1)), TLog#(TMul#(total_pages, page_size))), // PageOffset extends to SlotAddr
        Add#(f__, TLog#(total_pages), TLog#(TAdd#(total_pages, 1))),           // PageID extends to PageCount
        // General provisos
        Add#(g__, TLog#(num_resources), 32),
        Add#(h__, 16, 32),
        Add#(i__, TLog#(num_entries), 32)
    );

    RecvCommitToFIFOF#(SchedulerToPreemption) preempt_request_recv <- mkRecvCommitToFIFOF;
    RecvCommitToFIFOF#(SchedulerToPreemptionWithDest) preempt_request_fwd_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(DataWithTarget) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessageBits) into_preempt_recv <- mkRecvCommitToFIFOF;

    // CReg-based paged storage enabling concurrent enq (port 1) + deq (port 0)
    PagedRegFileOfFIFOs#(num_entries, total_pages, page_size, StorageType) storage <- mkConcurrentPagedRegFileOfFIFOs();

    // State is per storage *entry* (GlobalPortID slot), not per resource.
    Reg#(Vector#(num_entries, PreemptionTableState)) states <- mkReg(replicate(Draining));

    // Track which FIFO each port should read from
    Reg#(Vector#(num_resources, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read[2] <- mkCReg(2, replicate(tagged Invalid));
    Reg#(UInt#(TLog#(num_resources))) next_output_index <- mkWire;

    // Activity tracking: True in any cycle where a handler rule fires
    Reg#(Bool) did_something_dreg <- mkDReg(False);

    Array#(Reg#(Maybe#(DataWithTarget))) fwd_bypass <- mkCReg(2, tagged Invalid);

    // Initialize storage in two phases (after paged storage is ready):
    // 1) clear each entry
    // 2) enqueue an initial Tag_Divider into each entry
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(Bool) init_phase_enq <- mkReg(False);
    Reg#(UInt#(TAdd#(TLog#(num_entries), 1))) init_idx <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule ccplus;
        cc <= cc + 1;
    endrule

    rule init_clear if (!initialized &&& !init_phase_enq &&& storage.is_ready() &&& init_idx < fromInteger(valueOf(num_entries)));
        storage.clear(truncate(init_idx));
        if (init_idx + 1 == fromInteger(valueOf(num_entries))) begin
            init_phase_enq <= True;
            init_idx <= 0;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule init_enq if (!initialized &&& init_phase_enq &&& storage.is_ready() &&& init_idx < fromInteger(valueOf(num_entries)));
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
            init_idx <= init_idx + 1;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    // ----------------------------------------------------------------
    // handle_input (storage.enq @ CReg port 1)
    // ----------------------------------------------------------------
    rule handle_input if (initialized);
        did_something_dreg <= True;
        let in = into_preempt_recv.fifof.first();
        ChannelMessage in_cm = unpack(in);
        let loc = idToStorageLocation(in_cm.id);

        if (storage.notFull(loc)) begin
            case (in_cm.body) matches
                tagged Tag_Divider: begin
                    if (states[loc] == Storing) begin
                        states[loc] <= Draining;
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got divider, going to draining state", t, loc));
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        into_preempt_recv.fifof.deq();
                    end else begin
                        states[loc] <= Storing;
                        storage.enq(loc, tagged Tag_StopRead);
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got divider, enqueued Stop_Read, going to storing state", t, loc));
                    end
                end
                tagged Tag_Request .rq: begin
                    `DEBUG_PT_DISPLAY(("FATAL: Paged Preemption Table got Tag_Request on its main bus. This should not happen."));
                    if (states[loc] == Draining) begin
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got request, enqueued to storage", t, loc));
                        into_preempt_recv.fifof.deq();
                    end else begin
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("FATAL ERROR: [CC: ", t, "] PagedPreemptionTable: Port ", loc, ": Got request but not in draining state: ", fshow(in)));
                        $fatal(-1);
                    end
                end
                tagged Tag_Terminate .rq: begin
                    `DEBUG_PT_DISPLAY(("FATAL: Paged Preemption Table got Tag_Terminate on its main bus. This should not happen."));
                    if (states[loc] == Draining) begin
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got cancel, enqueued to storage", t, loc));
                        into_preempt_recv.fifof.deq();
                    end else begin
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("FATAL ERROR: [CC: ", t, "] PagedPreemptionTable: Port ", loc, ": Got cancel but not in draining state: ", fshow(in)));
                        $fatal(-1);
                    end
                end

                tagged Tag_Unblock .unb: begin
                    storage.enq(loc, tagged Tag_ChannelMessage in);
                    let t <- get_time();
                    `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got unblock token, enqueued to storage", t, loc));
                    into_preempt_recv.fifof.deq();
                end

                default: begin
                    if (states[loc] == Draining) begin
                        states[loc] <= Storing;
                        storage.enq(loc, tagged Tag_StopRead);
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Got data, enqueued Stop_Read, going to storing state", t, loc));
                    end else begin
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        into_preempt_recv.fifof.deq();
                        let t <- get_time();
                        `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: Stored message to FIFO ", loc, ", msg: ", fshow(in)));
                    end
                end
            endcase
        end else begin
            let t <- get_time();
            `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: Port ", loc, ": Storage full, cannot enqueue: ", fshow(in)));
        end
    endrule

    // ----------------------------------------------------------------
    // handle_startreading – Tag_StartReading from preempt_request channel
    // No storage access — fires concurrently with handle_input & handle_output
    // ----------------------------------------------------------------

    rule has_request;
        $display("has_request");
        let req = preempt_request_recv.fifof.first();
        $display("req: ", fshow(req));
    endrule 

    rule handle_startreading if (initialized);
        did_something_dreg <= True;
        let req = preempt_request_recv.fifof.first();
        let storage_loc = idToStorageLocation(get_scheduler_to_preemption_global_port_id(req));
        let active_read_loc = locationToLinear(req.Tag_StartReading.x, req.Tag_StartReading.y);

        if (req matches tagged Tag_StartReading .sr &&& states[storage_loc] == Draining &&& active_read[1][active_read_loc] matches tagged Invalid) begin
            let t <- get_time();
            `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: Handling request from port ", active_read_loc, " for ", fshow(req)));
            `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Request received while in draining state. It is now active", t, active_read_loc));
            preempt_request_recv.fifof.deq();
            let new_active_read = active_read[1];
            new_active_read[active_read_loc] = tagged Valid tuple3(sr.x, sr.y, sr.request_id);
            active_read[1] <= new_active_read;
        end else begin
            let t <- get_time();
            `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: StartReading received while NOT in draining state or while old read is NOT done yet. It has to wait. Active read is: ", t, active_read_loc, fshow(active_read[1][active_read_loc])));
            `DEBUG_PT_DISPLAY(("[CC: %d] StartReading is: ", t, fshow(req)));
        end
    endrule

    // ----------------------------------------------------------------
    // handle_fwd_bypass – drain the bypass CReg into from_preempt_send
    // ----------------------------------------------------------------
    (* descending_urgency = "handle_fwd_bypass, handle_output" *)
    rule handle_fwd_bypass if (initialized &&& fwd_bypass[0] matches tagged Valid .data &&& from_preempt_send.fifof.notFull());
        from_preempt_send.fifof.enq(data);
        fwd_bypass[0] <= tagged Invalid;
    endrule

    // ----------------------------------------------------------------
    // handle_request_fwd – Tag_Request/Tag_Terminate from preempt_request_fwd channel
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

    // ----------------------------------------------------------------
    // Output candidate selection
    // ----------------------------------------------------------------
    function entry_is_active(x) = isValid(x);
    function find_active(x) = findIndex(entry_is_active, x);

    function Maybe#(Bit#(num_entries)) decode_location(Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)) maybe_req);
        if (isValid(maybe_req)) begin
            let {x, y, id} = maybe_req.Valid;
            let loc = idToStorageLocation(id);
            Bit#(num_entries) one_hot = 1 << loc;
            return tagged Valid one_hot;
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
        let locs = map(decode_location, ar);
        let not_empty_vector = storage.notEmptyVector();
        Vector#(num_resources, Bool) legal_locs = map(filter_legal_locations(not_empty_vector), locs);
        let next_loc = findIndex(refl, legal_locs);
        if (next_loc matches tagged Valid .j) begin
            next_output_index <= j;
        end
    endrule

    // ----------------------------------------------------------------
    // handle_output
    // ----------------------------------------------------------------
    // handle_output (storage.deq @ CReg port 0)
    // Fires concurrently with handle_input/handle_request_fwd (different CReg ports).
    (* descending_urgency = "handle_output, handle_startreading" *)
    rule handle_output if (initialized &&& from_preempt_send.fifof.notFull());
        did_something_dreg <= True;
        let t <- get_time();
        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: Port %0d: Sending output", t, next_output_index));
        let dbg_loc = idToStorageLocation(tpl_3(active_read[0][next_output_index].Valid));
        `DEBUG_PT_DISPLAY(("[CC: %d] PagedPreemptionTable: The location is %0d", t, dbg_loc));
        `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: The state is ", fshow(states[dbg_loc])));

        let {x, y, id} = active_read[0][next_output_index].Valid;
        let loc = idToStorageLocation(id);

        let next = storage.first(loc);
        storage.deq(loc);

        if (next matches tagged Tag_ChannelMessage .msg) begin
            from_preempt_send.fifof.enq(DataWithTarget {data: msg, x: x, y: y});
            `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: Port ", next_output_index, ": Sent message from FIFO ", loc, ", Message: ", fshow(next)));
        end else begin
            `DEBUG_PT_DISPLAY(("[CC: ", t, "] PagedPreemptionTable: Port ", next_output_index, ": Next would be ", fshow(next), ", so we invalidate the active read"));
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

// ============================================================================
// mkPagedMultiPortPreemptionTable
// ============================================================================
module mkPagedMultiPortPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PagedMultiPortPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources, num_ports))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, total_pages),
        Add#(c__, 1, page_size),
        Add#(d__, TLog#(total_pages), TLog#(TMul#(total_pages, page_size))),
        Add#(e__, TLog#(TAdd#(page_size, 1)), TLog#(TMul#(total_pages, page_size))),
        Add#(f__, TLog#(total_pages), TLog#(TAdd#(total_pages, 1))),
        Add#(g__, TLog#(num_resources), 32),
        Add#(h__, TLog#(num_entries), 32)
    );
    Vector#(num_ports, PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources)) preemption_tables <- replicateM(mkPagedPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear));

    function get_preempt_request(x);
        PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) y = x;
        return y.preempt_request;
    endfunction
    function get_preempt_request_fwd(x);
        PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) y = x;
        return y.preempt_request_fwd;
    endfunction
    function get_from_preempt_maybe(x);
        PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) y = x;
        return y.from_preempt_maybe;
    endfunction
    function get_from_preempt(x);
        PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) y = x;
        return y.from_preempt;
    endfunction
    function get_into_preempt(x);
        PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) y = x;
        return y.into_preempt;
    endfunction
    function Bool is_not_initialized(PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) x);
        return !x.is_initialized();
    endfunction
    function Bool get_did_something(PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) x);
        return x.did_something();
    endfunction
    function Bool get_request_queue_empty(PagedPreemptionTable_IFC#(num_entries, total_pages, page_size, num_resources) x);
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
