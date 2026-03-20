import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import RegFile::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import Routing::*;
import InterconnectTypes::*;
import ActivityTypes::*;
import DReg::*;
import Stack::*;
import SchedulerStack::*;
import Configs::*;
import HandshakeTypes::*;
import SchedulerToPreemptionTypes::*;
import BankedSchedulerStacks::*;
import ActivityTracker::*;
import AllocationTracker::*;
import AllocateFIFOs::*;

`define DEBUG_SCHEDULER_DISPLAY(args) if (False) $display args

interface Scheduler#(numeric type num_resources, numeric type num_slots, type config_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_allocated(StreamID sid); 
    method Bool is_finished;

    interface FIFOF#(GlobalPortID) unblock_token_in_fifo;
    interface Vector#(num_resources, Reg#(NodeState)) activity_in_registers;
    interface FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic_fifo;
    interface Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table_fifos;
    interface Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table_fifos;
    interface FIFOF#(GlobalPortID) invalidate_target_fifo;
    interface Vector#(num_resources, FIFOF#(Tuple2#(config_type, Bit#(NUM_PORTS)))) requests_to_allocate_fifos;
endinterface

module mkScheduler#(
    Vector#(num_resources, Tuple2#(XLoc, YLoc)) unit_coords,
    ComputeType my_compute_type,
    module#(BankedSchedulerStacks#(num_resources)) mkStacks,
    module#(ActivityTracker#(num_resources)) mkActivity,
    module#(AllocationTracker#(num_resources, num_slots)) mkAlloc,
    module#(AllocateFIFOs#(num_resources, Tuple2#(config_type, Bit#(NUM_PORTS)))) mkAllocFIFOs
) (Scheduler#(num_resources, num_slots, config_type)) provisos 
    (Add#(a__, TLog#(num_slots), 16), 
    Add#(b__, TLog#(num_resources), 32), 
    FShow#(config_type), 
    Bits#(config_type, c__), 
    HasStreamID#(config_type),
    HasPlacement#(config_type),
    Add#(1, d__, num_slots),
    Add#(0, num_slots, MAX_STREAM_IDS_PER_TYPE));

    function Tuple2#(XLoc, YLoc) idToGlobalCoords(UInt#(TLog#(num_resources)) idx);
        return unit_coords[idx];
    endfunction

    function Maybe#(UInt#(TLog#(num_resources))) locationToResourceIdx(Location loc);
        function Bool coordMatch(Tuple2#(XLoc, YLoc) c);
            return tpl_1(c) == loc.x && tpl_2(c) == loc.y;
        endfunction
        return findIndex(coordMatch, unit_coords);
    endfunction

    FIFOF#(GlobalPortID) unblock_token_in <- mkFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table <- replicateM(mkPipelineFIFOF);
    FIFOF#(GlobalPortID) invalidate_target <- mkPipelineFIFOF;

    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), config_type) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location)) placements <- mkRegFileFull;

    BankedSchedulerStacks#(num_resources) banked_stacks <- mkStacks;
    ActivityTracker#(num_resources) activity_tracker <- mkActivity;
    AllocationTracker#(num_resources, num_slots) alloc_tracker <- mkAlloc;
    AllocateFIFOs#(num_resources, Tuple2#(config_type, Bit#(NUM_PORTS))) allocate_fifos <- mkAllocFIFOs;

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    Reg#(Bool) candidate_valid <- mkReg(False);
    Reg#(UInt#(TLog#(num_resources))) candidate_idx <- mkReg(0);
    Reg#(Bool) candidate_use_global <- mkReg(False);

    // Pipeline registers: dispatch_resolve -> dispatch_execute
    Reg#(Bool) dispatch_pending <- mkReg(False);
    Reg#(UInt#(TLog#(num_resources))) dispatch_idx <- mkRegU;
    Reg#(GlobalPortID) dispatch_next_node <- mkRegU;
    Reg#(Tuple2#(XLoc, YLoc)) dispatch_coords <- mkRegU;
    Reg#(config_type) dispatch_config <- mkRegU;
    Reg#(Bit#(NUM_PORTS)) dispatch_last_blocked <- mkReg(0);

    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location))) request_dest
        <- replicateM(mkRegFileFull);

    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    function Maybe#(UInt#(TLog#(num_resources))) find_inactive_avoiding_location(
        Maybe#(Location) avoid_m
    );
        let inactive = activity_tracker.allInactive();
        let mapped_valid = alloc_tracker.allMappedValid();

        function Bool isEligible(Integer i);
            if (avoid_m matches tagged Valid .avoid) begin
                let coords = unit_coords[i];
                return inactive[i] && !(tpl_1(coords) == avoid.x && tpl_2(coords) == avoid.y);
            end else
                return inactive[i];
        endfunction

        function Bool isEligUnmapped(Integer i) = isEligible(i) && !mapped_valid[i];
        function Bool isEligMapped(Integer i)   = isEligible(i) &&  mapped_valid[i];

        function Bool isTrue(Bool x) = x;
        Vector#(num_resources, Bool) unmapped_vec = genWith(isEligUnmapped);
        Vector#(num_resources, Bool) mapped_vec   = genWith(isEligMapped);
        let unmapped_res = findIndex(isTrue, unmapped_vec);
        let mapped_res   = findIndex(isTrue, mapped_vec);
        return isValid(unmapped_res) ? unmapped_res : mapped_res;
    endfunction

    function Bool all_stacks_not_full() = banked_stacks.allNotFull();
    function Bool any_stack_not_empty() = banked_stacks.anyNotEmpty();

    // ================================================================
    // Stage 1: find_candidate
    // ================================================================
    rule find_candidate if (started && !candidate_valid && !dispatch_pending);
        UInt#(16) best_tagged_ts = 0;

        let all_tops = banked_stacks.allTopMaybe();
        let inactive = activity_tracker.allInactive();

        Vector#(num_resources, Bool) ready_vec = ?;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ready_vec[i] = inactive[i] && isValid(all_tops[i]);

        Maybe#(UInt#(TLog#(num_resources))) best_tagged_ri = findElem(True, ready_vec);

        if (best_tagged_ri matches tagged Valid .ri &&& all_tops[ri] matches tagged Valid .entry)
            best_tagged_ts = tpl_4(entry);

        Maybe#(UInt#(TLog#(num_resources))) global_target_ri = tagged Invalid;
        UInt#(16) global_ts = 0;

        if (banked_stacks.globalTopMaybe() matches tagged Valid .entry) begin
            global_ts = tpl_4(entry);
            global_target_ri = find_inactive_avoiding_location(tpl_3(entry));
        end

        if (isValid(global_target_ri) && isValid(best_tagged_ri)) begin
            if (global_ts > best_tagged_ts) begin
                candidate_idx <= fromMaybe(?, global_target_ri);
                candidate_use_global <= True;
                candidate_valid <= True;
            end else begin
                candidate_idx <= fromMaybe(?, best_tagged_ri);
                candidate_use_global <= False;
                candidate_valid <= True;
            end
        end else if (isValid(global_target_ri)) begin
            candidate_idx <= fromMaybe(?, global_target_ri);
            candidate_use_global <= True;
            candidate_valid <= True;
        end else if (isValid(best_tagged_ri)) begin
            candidate_idx <= fromMaybe(?, best_tagged_ri);
            candidate_use_global <= False;
            candidate_valid <= True;
        end
    endrule

    // ================================================================
    // Stage 2: dispatch_resolve
    // Decision side: read stacks, lookup allocation, pop, update trackers.
    // Fills pipeline registers for dispatch_execute.
    // ================================================================
    (* descending_urgency = "dispatch_resolve, find_candidate" *)
    rule dispatch_resolve if (started && candidate_valid);
        let idx = candidate_idx;
        let use_global = candidate_use_global;

        Maybe#(SchedulerStackEntry) entry_m = tagged Invalid;
        if (use_global)
            entry_m = banked_stacks.globalTopMaybe();
        else
            entry_m = banked_stacks.allTopMaybe()[idx];

        if (entry_m matches tagged Valid .entry) begin
            let next_node = tpl_1(entry);
            let coords = idToGlobalCoords(idx);
            let allocated = alloc_tracker.lookup(next_node);

            if (allocated matches tagged Valid .v) begin
                activity_tracker.signalActivity(v);
            end else begin
                Bool fifos_ready = startreading_to_preemption_table[0].notFull;
                for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                    fifos_ready = fifos_ready && requests_to_preemption_table[i].notFull;
                fifos_ready = fifos_ready && allocate_fifos.allNotFull();

                if (fifos_ready) begin
                    if (use_global) begin
                        banked_stacks.globalPop();
                    end else begin
                        banked_stacks.pop(idx);
                    end
                    marked_as_ready.upd(truncate(next_node.sid.id), False);

                    let old_mapped = alloc_tracker.getMapping(idx);
                    alloc_tracker.setMapping(idx, tagged Valid next_node);
                    alloc_tracker.updateStreamToResource(truncate(next_node.sid.id), tagged Valid idx);
                    let next_config = configs.sub(truncate(next_node.sid.id));
                    let cur_last_blocked = activity_tracker.getLastBlocked(idx);

                    let seen_as_blocked = pack(cur_last_blocked) != 0;

                    if (old_mapped matches tagged Valid .g) begin
                        let v = g.sid;
                        invalidate_target.enq(GlobalPortID { sid: g.sid, pid: 0 });
                        blocked.upd(truncate(v.id), seen_as_blocked);
                    end

                    activity_tracker.signalNew(idx);

                    dispatch_idx <= idx;
                    dispatch_next_node <= next_node;
                    dispatch_coords <= coords;
                    dispatch_config <= next_config;
                    dispatch_last_blocked <= cur_last_blocked;
                    dispatch_pending <= True;
                end
            end
        end

        candidate_valid <= False;
    endrule

    // ================================================================
    // Stage 3: dispatch_execute
    // Output side: enqueue to allocate FIFOs, preemption tables, handle pending requests.
    // ================================================================
    rule dispatch_execute if (dispatch_pending);
        let idx = dispatch_idx;
        let next_node = dispatch_next_node;
        let coords = dispatch_coords;

        allocate_fifos.enq(idx, tuple2(dispatch_config, dispatch_last_blocked));

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let node = next_node;
            node.pid = fromInteger(i);
            startreading_to_preemption_table[i].enq(tagged Tag_StartReading StartReading { request_id: node, x: tpl_1(coords), y: tpl_2(coords) });
        end

        let sid_slot = truncate(next_node.sid.id);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (pending_request[i].sub(sid_slot) matches tagged Valid .rq) begin
                request_dest[i].upd(sid_slot, tagged Valid Location { x: tpl_1(coords), y: tpl_2(coords) });
                requests_to_preemption_table[i].enq(SchedulerToPreemptionWithDest {
                    stp: tagged Tag_Request rq,
                    dest_x: tpl_1(coords),
                    dest_y: tpl_2(coords)
                });
                pending_request[i].upd(sid_slot, tagged Invalid);
            end
        end

        dispatch_pending <= False;
    endrule

    // ================================================================
    // handle_unblock / drain_stale_unblock
    // ================================================================
    (* descending_urgency = "dispatch_resolve, handle_unblock" *)
    (* descending_urgency = "handle_unblock, find_candidate" *)
    rule handle_unblock if (started &&& unblock_token_in.notEmpty &&& all_stacks_not_full() &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == True);
        `DEBUG_SCHEDULER_DISPLAY(("Got unblock token from interconnect %s for unit of type %s", fshow(unblock_token_in.first), fshow(my_compute_type)));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = alloc_tracker.lookup2(x);
        if (still_mapped matches tagged Valid .v) begin
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is still mapped at slot %d, refreshing activity only", x.sid.id, v));
            activity_tracker.signalActivity2(v);
        end else if (!marked_as_ready.sub(truncate(x.sid.id))) begin 
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is marked as ready", x.sid.id));
            marked_as_ready.upd(truncate(x.sid.id), True);
            let placement = placements.sub(truncate(x.sid.id));
            let entry = tuple4(x, False, tagged Invalid, ready_counter);
            ready_counter <= ready_counter + 1;
            if (placement matches tagged Valid .loc) begin
                let maybe_ri = locationToResourceIdx(loc);
                if (maybe_ri matches tagged Valid .ri) begin
                    banked_stacks.push(ri, entry);
                end else begin
                    banked_stacks.globalPush(entry);
                end
            end else begin
                banked_stacks.globalPush(entry);
            end
        end else begin 
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is already marked as ready", x.sid.id));
        end 
        
        blocked.upd(truncate(x.sid.id), False);
        `DEBUG_SCHEDULER_DISPLAY(("Node %d is now unblocked", x.sid.id));
    endrule 

    (* descending_urgency = "handle_unblock, drain_stale_unblock" *)
    (* descending_urgency = "drain_stale_unblock, find_candidate" *)
    rule drain_stale_unblock if (started &&& unblock_token_in.notEmpty &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == False);
        `DEBUG_SCHEDULER_DISPLAY(("Draining stale unblock token %s for unit of type %s (stream not marked as blocked)", fshow(unblock_token_in.first), fshow(my_compute_type)));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = alloc_tracker.lookup3(x);
        if (still_mapped matches tagged Valid .v) begin
            activity_tracker.signalActivity3(v);
            `DEBUG_SCHEDULER_DISPLAY(("Stale unblock: node %d still mapped at slot %d, refreshing activity", x.sid.id, v));
        end
    endrule

    // ================================================================
    // handle_request
    // ================================================================
    rule has_request if (started &&& request_from_ic.notEmpty &&&
        tpl_2(request_from_ic.first) matches tagged Tag_Request .rq &&&
        rq.request_id.sid.compute_type == my_compute_type
    );
        `DEBUG_SCHEDULER_DISPLAY( ("There is a pending request for this scheduler: ", fshow(request_from_ic.first)) );
    endrule 

    function Bool is_for_me(RequestChannel rq);
        Bool p = ?;
        case (rq) matches 
            tagged Tag_Request .rq: p = rq.request_id.sid.compute_type == my_compute_type;
            tagged Tag_Terminate .rq: p = rq.request_id.sid.compute_type == my_compute_type;
            default: p = False;
        endcase 
        return p;
    endfunction 

    function GlobalPortID get_global_port_id(RequestChannel rq);
        GlobalPortID p = ?;
        case (rq) matches 
            tagged Tag_Request .rq: p = rq.request_id;
            tagged Tag_Terminate .rq: p = rq.request_id;
            default: p = ?;
        endcase 
        return p;
    endfunction 

    function SchedulerToPreemption get_scheduler_to_preemption(RequestChannel rq);
        SchedulerToPreemption p = ?;
        case (rq) matches 
            tagged Tag_Request .rq: p = tagged Tag_Request rq;
            tagged Tag_Terminate .rq: p = tagged Tag_Terminate rq;
        endcase 
        return p;
    endfunction 

    (* descending_urgency = "dispatch_resolve, handle_request" *)
    (* descending_urgency = "dispatch_resolve, drain_stale_unblock" *)
    (* descending_urgency = "dispatch_execute, handle_request" *)
    (* descending_urgency = "handle_unblock, handle_request" *)
    (* descending_urgency = "drain_stale_unblock, handle_request" *)
    (* descending_urgency = "handle_request, find_candidate" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY( ("Got new address request from interconnect %s for unit of type %s", fshow(request_from_ic.first), fshow(my_compute_type)) );
        let req_tup = request_from_ic.first;
        let requestor_loc = tpl_1(req_tup);
        let rq = tpl_2(req_tup);

        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                let allocated = alloc_tracker.lookup4(id);
                let is_ready = marked_as_ready.sub(truncate(id.sid.id));
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);

                if (allocated matches tagged Valid .v) begin
                    activity_tracker.signalActivity4(v);
                    `DEBUG_SCHEDULER_DISPLAY(("Request: target %s allocated at resource %d", fshow(id), v));
                    if (requests_to_preemption_table[id.pid].notFull) begin
                        request_from_ic.deq;
                        let coords = idToGlobalCoords(v);
                        request_dest[id.pid].upd(sid_slot, tagged Valid Location { x: coords.fst, y: coords.snd });
                        requests_to_preemption_table[id.pid].enq(SchedulerToPreemptionWithDest {
                            stp: tagged Tag_Request rq_type,
                            dest_x: coords.fst,
                            dest_y: coords.snd
                        });
                    end
                end else begin
                    `DEBUG_SCHEDULER_DISPLAY(("Request: target %s not allocated, buffering", fshow(id)));
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid rq_type);
                    request_dest[id.pid].upd(sid_slot, tagged Invalid);
                    if (!is_ready &&& all_stacks_not_full()) begin
                        marked_as_ready.upd(truncate(id.sid.id), True);
                        let placement = placements.sub(truncate(id.sid.id));
                        let entry = tuple4(id, True, tagged Valid requestor_loc, ready_counter);
                        ready_counter <= ready_counter + 1;
                        if (placement matches tagged Valid .loc) begin
                            let maybe_ri = locationToResourceIdx(loc);
                            if (maybe_ri matches tagged Valid .ri) begin
                                banked_stacks.push(ri, entry);
                            end else begin
                                banked_stacks.globalPush(entry);
                            end
                        end else begin
                            banked_stacks.globalPush(entry);
                        end
                    end
                end
            end

            tagged Tag_Terminate .rq_type: begin
                let id = rq_type.request_id;
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);
                let dest = request_dest[id.pid].sub(sid_slot);

                if (dest matches tagged Valid .loc) begin
                    if (requests_to_preemption_table[id.pid].notFull) begin
                        `DEBUG_SCHEDULER_DISPLAY(("Terminate: routing to stored dest %s", fshow(loc)));
                        request_from_ic.deq;
                        request_dest[id.pid].upd(sid_slot, tagged Invalid);
                        requests_to_preemption_table[id.pid].enq(SchedulerToPreemptionWithDest {
                            stp: tagged Tag_Terminate rq_type,
                            dest_x: loc.x,
                            dest_y: loc.y
                        });
                    end
                end else begin
                    `DEBUG_SCHEDULER_DISPLAY(("Terminate: no routing entry, killing pending for %s", fshow(id)));
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Invalid);
                end
            end
        endcase
    endrule

    // ================================================================
    // Methods
    // ================================================================
    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("Writing to id %d: Instruction", id, fshow(cfg)));
        configs.upd(id, cfg);
        blocked.upd(id, False);
        marked_as_ready.upd(id, is_ready);
        alloc_tracker.updateStreamToResource(id, tagged Invalid);
        let placement = getPlacement(cfg);
        placements.upd(id, placement);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            request_dest[i].upd(id, tagged Invalid);
            pending_request[i].upd(id, tagged Invalid);
        end
        if (is_ready) begin
            let gpid = GlobalPortID {sid: getStreamID(cfg), pid: 0};
            let entry = tuple4(gpid, False, tagged Invalid, ready_counter);
            ready_counter <= ready_counter + 1;
            if (placement matches tagged Valid .loc) begin
                let maybe_ri = locationToResourceIdx(loc);
                if (maybe_ri matches tagged Valid .ri) begin
                    banked_stacks.push(ri, entry);
                end else begin
                    banked_stacks.globalPush(entry);
                end
            end else begin
                banked_stacks.globalPush(entry);
            end
        end
    endmethod

    method Action start();
        started <= True;
        activity_tracker.start();
    endmethod 

    method Bool is_allocated(StreamID sid) = alloc_tracker.isAllocated(sid);

    method Bool is_finished();
        let inactive = activity_tracker.allInactive2();
        function Bool isTrue(Bool x) = x;
        return started && all(isTrue, inactive) && !any_stack_not_empty();
    endmethod 

    interface unblock_token_in_fifo = unblock_token_in;
    interface activity_in_registers = activity_tracker.activity_in_regs;
    interface request_from_ic_fifo = request_from_ic;
    interface requests_to_preemption_table_fifos = requests_to_preemption_table;
    interface startreading_to_preemption_table_fifos = startreading_to_preemption_table;
    interface invalidate_target_fifo = invalidate_target;
    interface requests_to_allocate_fifos = allocate_fifos.fifos;

endmodule
