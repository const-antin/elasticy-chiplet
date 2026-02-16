import Vector::*;
import RegFile::*;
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
import PreemptionTable::*;          // for StorageType, PreemptionTableState
import PagedPreemptionTable::*;     // for PagedPreemptionTable_IFC, PagedMultiPortPreemptionTable_IFC
import DReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PREEMPTIONTABLE
    `define DEBUG_DPT_DISPLAY(args) $display args
`else
    `define DEBUG_DPT_DISPLAY(args) if (False) $display args
`endif

// ============================================================================
// mkDynamicPagedPreemptionTable
//
// Like mkPagedPreemptionTable but with an internal CAM for stream-ID-to-slot
// mapping.  No user-supplied idToStorageLocation / storageLocationToId needed.
//
// On first encounter of a GlobalPortID (in handle_input or handle_request),
// a free slot is allocated from an internal counter, and the initial
// Tag_Divider is enqueued.  The triggering message stalls for one cycle
// and is processed normally on its next firing.
//
// Scheduling: uses ConcurrentPagedRegFileOfFIFOs (CReg-based metadata) so
// handle_output (deq, CReg port 0) and handle_input (enq, CReg port 1) can
// fire concurrently every cycle.  The old CC%3 time-division scheduling is
// removed.  handle_startreading is split into _activate (no storage ops,
// concurrent with everything) and _alloc (calls storage.enq, mutually
// exclusive with the other enqueue rules).
//
// Parameters:
//   max_active_entries – maximum number of distinct GlobalPortIDs active
//                        at any time (bounds hardware CAM size)
//   total_pages        – shared page pool size
//   page_size          – elements per page
//   num_resources      – downstream resource count (for active-read tracking)
// ============================================================================
module mkDynamicPagedPreemptionTable#(
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources))
    provisos(
        Add#(a__, 1, max_active_entries),
        Add#(b__, 1, total_pages),
        Add#(c__, 1, page_size),
        // PagedRegFileOfFIFOs provisos
        Add#(d__, TLog#(total_pages), TLog#(TMul#(total_pages, page_size))),
        Add#(e__, TLog#(TAdd#(page_size, 1)), TLog#(TMul#(total_pages, page_size))),
        Add#(f__, TLog#(total_pages), TLog#(TAdd#(total_pages, 1))),
        // General provisos
        Add#(g__, TLog#(num_resources), 32),
        Add#(h__, 16, 32),
        Add#(i__, TLog#(max_active_entries), 32)
    );

    // ----------------------------------------------------------------
    // CAM – maps GlobalPortID -> slot index
    // ----------------------------------------------------------------
    // Each entry is Invalid (free) or Valid (occupied by a GlobalPortID).
    Vector#(max_active_entries, Reg#(Maybe#(GlobalPortID))) cam <- replicateM(mkReg(tagged Invalid));

    // Next free slot counter – starts at 0, incremented on each allocation.
    // When it reaches max_active_entries, no more allocations are possible.
    Reg#(UInt#(TAdd#(TLog#(max_active_entries), 1))) next_free_slot <- mkReg(0);

    // CAM lookup: find the slot index for a given GlobalPortID.
    // Returns Invalid if the ID is not yet allocated.
    function Bool camMatch(GlobalPortID id, Reg#(Maybe#(GlobalPortID)) entry);
        Bool r = False;
        if (entry matches tagged Valid .stored_id &&& stored_id == id)
            r = True;
        return r;
    endfunction

    function Maybe#(UInt#(TLog#(max_active_entries))) camLookup(GlobalPortID id);
        let idx = findIndex(camMatch(id), cam);
        return idx;
    endfunction

    // ----------------------------------------------------------------
    // Core state
    // ----------------------------------------------------------------
    RecvCommitToFIFOF#(SchedulerToPreemption) preempt_request_recv <- mkRecvCommitToFIFOF;
    RecvCommitToFIFOF#(SchedulerToPreemption) preempt_request_fwd_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(DataWithTarget) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessage) into_preempt_recv <- mkRecvCommitToFIFOF;

    // CReg-based paged storage enabling concurrent enq (port 1) + deq (port 0)
    PagedRegFileOfFIFOs#(max_active_entries, total_pages, page_size, StorageType) storage <- mkConcurrentPagedRegFileOfFIFOs();

    // Per-slot state (RegFile for O(1) read/write – no wide mux)
    RegFile#(UInt#(TLog#(max_active_entries)), PreemptionTableState) states <- mkRegFileFull;

    // Active-read tracking.  Each entry caches the resolved slot index (4th
    // element) so that decode_location / handle_output avoid CAM lookups.
    //   Tuple4#(XLoc, YLoc, GlobalPortID, UInt#(TLog#(max_active_entries)))
    Reg#(Vector#(num_resources, Maybe#(Tuple4#(XLoc, YLoc, GlobalPortID, UInt#(TLog#(max_active_entries)))))) active_read[2] <- mkCReg(2, replicate(tagged Invalid));
    Reg#(UInt#(TLog#(num_resources))) next_output_index <- mkWire;

    // Pending-drain tracking per physical location (CReg for concurrent access).
    //   Port 0 = handle_output (sets pending_drain when StopRead invalidates active_read)
    //   Port 1 = handle_input  (clears pending_drain when Tag_Divider arrives)
    // Starts as Invalid so first-time configurations proceed immediately.
    Array#(Reg#(Vector#(num_resources, Maybe#(UInt#(TLog#(max_active_entries)))))) pending_drain <- mkCReg(2, replicate(tagged Invalid));

    // Bypass register for fast-forwarding (CReg for concurrent access).
    //   Port 0 = handle_bypass_output (reads & clears)
    //   Port 1 = handle_request_fwd   (writes new bypass data)
    Array#(Reg#(Maybe#(DataWithTarget))) bypass_reg <- mkCReg(2, tagged Invalid);

    // Activity tracking: True in any cycle where a handler rule fires
    Reg#(Bool) did_something_dreg <- mkDReg(False);

    // Initialization – simply wait for PagedRegFileOfFIFOs to be ready.
    // No per-entry clear / Tag_Divider loop needed; slots are allocated on
    // demand and get their Tag_Divider at allocation time.
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule ccplus;
        cc <= cc + 1;
    endrule

    rule mark_initialized if (!initialized &&& storage.is_ready());
        initialized <= True;
    endrule

    // ----------------------------------------------------------------
    // allocateSlot – internal helper
    //
    // Allocates a new CAM slot for `id`, enqueues the initial Tag_Divider,
    // and sets the state to Draining.  Returns the new slot index on
    // success, or Invalid if the CAM is full.
    // ----------------------------------------------------------------
    function ActionValue#(Maybe#(UInt#(TLog#(max_active_entries)))) allocateSlot(GlobalPortID id);
        actionvalue
            if (next_free_slot < fromInteger(valueOf(max_active_entries))) begin
                UInt#(TLog#(max_active_entries)) slot = truncate(next_free_slot);
                cam[slot] <= tagged Valid id;
                next_free_slot <= next_free_slot + 1;

                // Set initial state
                states.upd(slot, Draining);

                // Enqueue initial Tag_Divider
                StorageType tag_div = tagged Tag_ChannelMessage ChannelMessage {
                    body: tagged Tag_Divider,
                    id: id,
                    ctr: 0
                };
                storage.enq(slot, tag_div);

                let t <- get_time();
                `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Allocated slot %0d for %s", t, slot, fshow(id)));
                return tagged Valid slot;
            end else begin
                let t <- get_time();
                `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: CAM full, cannot allocate for %s", t, fshow(id)));
                return tagged Invalid;
            end
        endactionvalue
    endfunction

    // ----------------------------------------------------------------
    // handle_input (storage.enq @ CReg port 1)
    //
    // If the GlobalPortID is unknown, allocate a slot (stall the message).
    // If the GlobalPortID is known, process the message normally.
    // ----------------------------------------------------------------
    rule handle_input if (initialized);
        did_something_dreg <= True;
        let in = into_preempt_recv.fifof.first();
        let maybe_loc = camLookup(in.id);

        if (maybe_loc matches tagged Invalid) begin
            let _alloc <- allocateSlot(in.id);
        end else begin
            let loc = maybe_loc.Valid;

            if (storage.notFull(loc)) begin
                case (in.body) matches
                    tagged Tag_Divider: begin
                        if (states.sub(loc) == Storing) begin
                            states.upd(loc, Draining);
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got divider, going to draining state", t, loc));
                            storage.enq(loc, tagged Tag_ChannelMessage in);
                            into_preempt_recv.fifof.deq();

                            // Old data drain complete – clear pending_drain (CReg port 1)
                            Vector#(num_resources, Maybe#(UInt#(TLog#(max_active_entries)))) pd = pending_drain[1];
                            for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                                if (pd[i] matches tagged Valid .s &&& s == loc)
                                    pd[i] = tagged Invalid;
                            end
                            pending_drain[1] <= pd;
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Clearing pending_drain for slot %0d", t, loc, loc));
                        end else begin
                            states.upd(loc, Storing);
                            storage.enq(loc, tagged Tag_StopRead);
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got divider, enqueued Stop_Read, going to storing state", t, loc));
                        end
                    end
                    tagged Tag_Request .rq: begin
                        `DEBUG_DPT_DISPLAY(("FATAL: DynPT got Tag_Request on its main bus. This should not happen."));
                        if (states.sub(loc) == Draining) begin
                            storage.enq(loc, tagged Tag_ChannelMessage in);
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got request, enqueued to storage", t, loc));
                            into_preempt_recv.fifof.deq();
                        end else begin
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("FATAL ERROR: [CC: %d] DynPT: Port %0d: Got request but not in draining state: %s", t, loc, fshow(in)));
                            $fatal(-1);
                        end
                    end
                    tagged Tag_Terminate .rq: begin
                        `DEBUG_DPT_DISPLAY(("FATAL: DynPT got Tag_Terminate on its main bus. This should not happen."));
                        if (states.sub(loc) == Draining) begin
                            storage.enq(loc, tagged Tag_ChannelMessage in);
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got cancel, enqueued to storage", t, loc));
                            into_preempt_recv.fifof.deq();
                        end else begin
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("FATAL ERROR: [CC: %d] DynPT: Port %0d: Got cancel but not in draining state: %s", t, loc, fshow(in)));
                            $fatal(-1);
                        end
                    end

                    tagged Tag_Unblock .unb: begin
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got unblock token, enqueued to storage", t, loc));
                        into_preempt_recv.fifof.deq();
                    end

                    default: begin
                        if (states.sub(loc) == Draining) begin
                            states.upd(loc, Storing);
                            storage.enq(loc, tagged Tag_StopRead);
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Got data, enqueued Stop_Read, going to storing state", t, loc));
                        end else begin
                            storage.enq(loc, tagged Tag_ChannelMessage in);
                            into_preempt_recv.fifof.deq();
                            let t <- get_time();
                            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Stored message to FIFO %0d, msg: %s", t, loc, fshow(in)));
                        end
                    end
                endcase
            end else begin
                let t <- get_time();
                `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Storage full, cannot enqueue: %s", t, loc, fshow(in)));
            end
        end
    endrule

    // ----------------------------------------------------------------
    // handle_startreading_activate — common path (no storage ops)
    //
    // GlobalPortID already in CAM: just update active_read.
    // Fires concurrently with handle_input and handle_output (no storage conflict).
    // ----------------------------------------------------------------
    rule handle_startreading_activate if (initialized
            &&& camLookup(get_scheduler_to_preemption_global_port_id(preempt_request_recv.fifof.first())) matches tagged Valid .storage_loc);
        did_something_dreg <= True;
        let req = preempt_request_recv.fifof.first();
        let active_read_loc = locationToLinear(req.Tag_StartReading.x, req.Tag_StartReading.y);

        if (req matches tagged Tag_StartReading .sr &&& states.sub(storage_loc) == Draining &&& active_read[1][active_read_loc] matches tagged Invalid &&& pending_drain[1][active_read_loc] matches tagged Invalid) begin
            let t <- get_time();
            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Handling request from port %d for %s", t, active_read_loc, fshow(req)));
            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Request received while in draining state. It is now active", t, active_read_loc));
            preempt_request_recv.fifof.deq();
            let new_active_read = active_read[1];
            new_active_read[active_read_loc] = tagged Valid tuple4(sr.x, sr.y, sr.request_id, storage_loc);
            active_read[1] <= new_active_read;
        end else begin
            let t <- get_time();
            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: StartReading received while NOT in draining state or while old read is NOT done yet. It has to wait. Active read is: ", t, active_read_loc, fshow(active_read[1][active_read_loc])));
            `DEBUG_DPT_DISPLAY(("[CC: %d] StartReading is: ", t, fshow(req)));
        end
    endrule

    // ----------------------------------------------------------------
    // handle_startreading_alloc — rare path (calls allocateSlot → storage.enq)
    //
    // GlobalPortID NOT in CAM: allocate a new slot.
    // Mutually exclusive with handle_input and handle_request_fwd (all enq).
    // ----------------------------------------------------------------
    (* descending_urgency = "handle_input, handle_startreading_alloc" *)
    rule handle_startreading_alloc if (initialized
            &&& camLookup(get_scheduler_to_preemption_global_port_id(preempt_request_recv.fifof.first())) matches tagged Invalid);
        did_something_dreg <= True;
        let req = preempt_request_recv.fifof.first();
        let gpid = get_scheduler_to_preemption_global_port_id(req);
        let _alloc <- allocateSlot(gpid);
    endrule

    // ----------------------------------------------------------------
    // handle_request_fwd – cc%3 == 1, Tag_Request/Tag_Terminate from preempt_request_fwd channel
    //
    // If the GlobalPortID is unknown, allocate a slot (stall the request).
    // If the GlobalPortID is known, enqueue to storage — OR bypass
    // directly to the output when the target's FIFO is empty and an
    // active_read already exists for the slot (fast-forward path).
    // ----------------------------------------------------------------

    // Helper: scan active_read for a resource that is reading `slot`.
    // Returns the (x, y) coordinates if found, Invalid otherwise.
    function Maybe#(Tuple2#(XLoc, YLoc)) findActiveReadForSlot(
        UInt#(TLog#(max_active_entries)) slot
    );
        Maybe#(Tuple2#(XLoc, YLoc)) result = tagged Invalid;
        Vector#(num_resources, Maybe#(Tuple4#(XLoc, YLoc, GlobalPortID, UInt#(TLog#(max_active_entries))))) ar = active_read[1];
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            if (ar[i] matches tagged Valid .tup &&& tpl_4(tup) == slot)
                result = tagged Valid tuple2(tpl_1(tup), tpl_2(tup));
        end
        return result;
    endfunction

    // handle_request_fwd (storage.enq @ CReg port 1 OR bypass_reg[1])
    // Mutually exclusive with handle_input (both may call storage.enq).
    // handle_input gets priority.
    (* descending_urgency = "handle_input, handle_request_fwd" *)
    (* descending_urgency = "handle_request_fwd, handle_startreading_alloc" *)
    (* descending_urgency = "handle_request_fwd, handle_startreading_activate" *)
    rule handle_request_fwd if (initialized);
        let req = preempt_request_fwd_recv.fifof.first();
        let gpid = get_scheduler_to_preemption_global_port_id(req);
        let maybe_loc = camLookup(gpid);

        if (maybe_loc matches tagged Invalid) begin
            let _alloc <- allocateSlot(gpid);
        end else begin
            let storage_loc = maybe_loc.Valid;

            // Bypass condition: FIFO for this slot is empty, some resource
            // already has an active_read for this slot, and no bypass is
            // already pending.  bypass_reg[1] = CReg port 1 (sees port 0 clear).
            Bool fifo_empty = !storage.notEmptyEnqView(storage_loc);
            let bypass_target = findActiveReadForSlot(storage_loc);
            Bool can_bypass = fifo_empty
                              && isValid(bypass_target)
                              && !isValid(bypass_reg[1]);

            if (req matches tagged Tag_Request .rq &&& states.sub(storage_loc) == Draining) begin
                preempt_request_fwd_recv.fifof.deq();

                let msg = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                    id: rq.request_id,
                    ctr: 0
                };

                if (can_bypass) begin
                    let coords = bypass_target.Valid;
                    bypass_reg[1] <= tagged Valid DataWithTarget {
                        data: msg, x: tpl_1(coords), y: tpl_2(coords)
                    };
                    let t <- get_time();
                    `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: BYPASS: Staged request for slot %0d into bypass register", t, storage_loc));
                end else begin
                    storage.enq(storage_loc, tagged Tag_ChannelMessage msg);
                end
            end else if (req matches tagged Tag_Terminate .rq &&& states.sub(storage_loc) == Draining) begin
                preempt_request_fwd_recv.fifof.deq();

                let msg = ChannelMessage {
                    body: tagged Tag_Terminate ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                    id: rq.request_id,
                    ctr: 0
                };

                if (can_bypass) begin
                    let coords = bypass_target.Valid;
                    bypass_reg[1] <= tagged Valid DataWithTarget {
                        data: msg, x: tpl_1(coords), y: tpl_2(coords)
                    };
                    let t <- get_time();
                    `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: BYPASS: Staged terminate for slot %0d into bypass register", t, storage_loc));
                end else begin
                    storage.enq(storage_loc, tagged Tag_ChannelMessage msg);
                end
            end else begin
                let t <- get_time();
                `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Request/Terminate received while NOT in draining state. It has to wait.", t, storage_loc));
                `DEBUG_DPT_DISPLAY(("[CC: %d] Request is: ", t, fshow(req)));
            end
        end
    endrule

    // ----------------------------------------------------------------
    // Output candidate selection
    //
    // Uses the cached slot index from active_read (4th tuple element)
    // so NO CAM lookups are needed on the output path.
    // ----------------------------------------------------------------
    function Maybe#(Bit#(max_active_entries)) decode_location(Maybe#(Tuple4#(XLoc, YLoc, GlobalPortID, UInt#(TLog#(max_active_entries)))) maybe_req);
        if (maybe_req matches tagged Valid .tup) begin
            let slot = tpl_4(tup);
            Bit#(max_active_entries) one_hot = 1 << slot;
            return tagged Valid one_hot;
        end
        else begin
            return tagged Invalid;
        end
    endfunction

    function Bool filter_legal_locations(Bit#(max_active_entries) not_empty_vector, Maybe#(Bit#(max_active_entries)) maybe_loc);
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
    // handle_bypass_output — bypass register (CReg port 0)
    //
    // Sends bypass data with priority over normal storage drain.
    // Fires concurrently with handle_request_fwd (CReg port 1 writes new bypass).
    // ----------------------------------------------------------------
    (* descending_urgency = "handle_bypass_output, handle_output" *)
    rule handle_bypass_output if (initialized
                                  &&& bypass_reg[0] matches tagged Valid .bdata
                                  &&& from_preempt_send.fifof.notFull());
        from_preempt_send.fifof.enq(bdata);
        bypass_reg[0] <= tagged Invalid;
        let t <- get_time();
        `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: BYPASS: Sent bypassed message to output", t));
    endrule

    // ----------------------------------------------------------------
    // handle_output (storage.deq @ CReg port 0)
    //
    // Uses cached slot index from active_read – no CAM lookup.
    // Fires concurrently with handle_input/handle_request_fwd (different CReg ports).
    // ----------------------------------------------------------------
    (* descending_urgency = "handle_output, handle_startreading_activate" *)
    (* descending_urgency = "handle_output, handle_startreading_alloc" *)
    rule handle_output if (initialized &&& from_preempt_send.fifof.notFull());
        did_something_dreg <= True;
        let t <- get_time();
        let tup = active_read[0][next_output_index].Valid;
        let x = tpl_1(tup);
        let y = tpl_2(tup);
        let id = tpl_3(tup);
        let loc = tpl_4(tup);

        `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Sending output", t, next_output_index));
        `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: The location is %0d", t, loc));
        `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: The state is %s", t, fshow(states.sub(loc))));

        let next = storage.first(loc);
        storage.deq(loc);

        if (next matches tagged Tag_ChannelMessage .msg) begin
            from_preempt_send.fifof.enq(DataWithTarget {data: msg, x: x, y: y});
            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Sent message from FIFO %0d, Message: %s", t, next_output_index, loc, fshow(next)));
        end else begin
            `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Next would be %s, so we invalidate the active read", t, next_output_index, fshow(next)));

            // If the old stream's data drain is still in progress (state Storing),
            // block new Tag_StartReading for this physical location until the
            // old stream's Tag_Divider arrives (Storing -> Draining).
            // pending_drain[0] = CReg port 0 (handle_output writes early)
            if (states.sub(loc) == Storing) begin
                let new_pd = pending_drain[0];
                new_pd[next_output_index] = tagged Valid loc;
                pending_drain[0] <= new_pd;
                `DEBUG_DPT_DISPLAY(("[CC: %d] DynPT: Port %0d: Old stream slot %0d still draining, setting pending_drain", t, next_output_index, loc));
            end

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
// mkDynamicPagedMultiPortPreemptionTable
// ============================================================================
module mkDynamicPagedMultiPortPreemptionTable#(
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PagedMultiPortPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources, num_ports))
    provisos(
        Add#(a__, 1, max_active_entries),
        Add#(b__, 1, total_pages),
        Add#(c__, 1, page_size),
        Add#(d__, TLog#(total_pages), TLog#(TMul#(total_pages, page_size))),
        Add#(e__, TLog#(TAdd#(page_size, 1)), TLog#(TMul#(total_pages, page_size))),
        Add#(f__, TLog#(total_pages), TLog#(TAdd#(total_pages, 1))),
        Add#(g__, TLog#(num_resources), 32),
        Add#(h__, TLog#(max_active_entries), 32)
    );
    Vector#(num_ports, PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources)) preemption_tables <- replicateM(mkDynamicPagedPreemptionTable(locationToLinear));

    function get_preempt_request(x);
        PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) y = x;
        return y.preempt_request;
    endfunction
    function get_preempt_request_fwd(x);
        PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) y = x;
        return y.preempt_request_fwd;
    endfunction
    function get_from_preempt_maybe(x);
        PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) y = x;
        return y.from_preempt_maybe;
    endfunction
    function get_from_preempt(x);
        PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) y = x;
        return y.from_preempt;
    endfunction
    function get_into_preempt(x);
        PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) y = x;
        return y.into_preempt;
    endfunction
    function Bool is_not_initialized(PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) x);
        return !x.is_initialized();
    endfunction
    function Bool get_did_something(PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) x);
        return x.did_something();
    endfunction
    function Bool get_request_queue_empty(PagedPreemptionTable_IFC#(max_active_entries, total_pages, page_size, num_resources) x);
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
