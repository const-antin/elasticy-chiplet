import Vector::*;
import FIFO::*;
import FIFOF::*;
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
import Configs::*;
import HandshakeTypes::*;
import SchedulerToPreemptionTypes::*;
import BankedSchedulerStacks::*;
import SchedulerStack::*;
import ActivityTracker::*;
import AllocationTracker::*;
`include "DebugFlags.bsv"

`ifdef DEBUG_SCHEDULER
    // Single-arg macro trick: pass the *entire* $display argument list as one
    // parenthesized token, e.g.:
    //   `DEBUG_SCHEDULER_DISPLAY(("msg", arg1, arg2, ...));
    // This avoids needing variadic macros.
    `define DEBUG_SCHEDULER_DISPLAY(args) $display args
`else
    // Keep argument parsing/typing intact, but never execute.
    `define DEBUG_SCHEDULER_DISPLAY(args) if (False) $display args
`endif

interface Scheduler#(numeric type num_resources, numeric type num_slots, type config_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_allocated(StreamID sid); 
    method Bool is_finished;
endinterface

module mkScheduler#(
    FIFOF#(GlobalPortID) unblock_token_in, // This comes from compute units that received unblock tokens

    Vector#(num_resources, Reg#(NodeState)) activity_in, // Is a compute unit active rn? If no, why not?
    Vector#(num_resources, function ActionValue#(Bit#(NUM_PORTS)) configure(config_type s, Bit#(NUM_PORTS) blocked)) allocate, // Methods to change allocation on the compute units
    
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic, // Interconnect enqueues lookup requests here
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table, // Tag_Request/Tag_Terminate forwarding with destination, per port
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table, // Tag_StartReading, per port

    FIFOF#(GlobalPortID) invalidate_target,

    Vector#(num_resources, Tuple2#(XLoc, YLoc)) unit_coords,

    ComputeType my_compute_type
) (Scheduler#(num_resources, num_slots, config_type)) provisos 
    (Add#(a__, TLog#(num_slots), 16), 
    Add#(b__, TLog#(num_resources), 32), 
    FShow#(config_type), 
    Bits#(config_type, c__), 
    HasStreamID#(config_type),
    HasPlacement#(config_type),
    Add#(1, d__, num_resources),
    Add#(1, e__, num_slots));

    function Tuple2#(XLoc, YLoc) idToGlobalCoords(UInt#(TLog#(num_resources)) idx);
        return unit_coords[idx];
    endfunction

    function Maybe#(UInt#(TLog#(num_resources))) locationToResourceIdx(Location loc);
        function Bool coordsMatch(Tuple2#(XLoc, YLoc) c) = (tpl_1(c) == loc.x && tpl_2(c) == loc.y);
        return findIndex(coordsMatch, unit_coords);
    endfunction
    
    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), config_type) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location)) placements <- mkRegFileFull;

    BankedSchedulerStacks#(num_resources) banked_stacks <- mkBankedSchedulerStacks;
    ActivityTracker#(num_resources) activity_tracker <- mkActivityTracker;
    AllocationTracker#(num_resources, num_slots) alloc_tracker <- mkAllocationTracker;

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    // Per-port routing table: maps SID slot -> destination where a Request was forwarded
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location))) request_dest
        <- replicateM(mkRegFileFull);

    // Per-port pending buffer: maps SID slot -> buffered Request for unallocated targets
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    rule wire_activity_in;
        writeVReg(activity_tracker.activity_in_regs, readVReg(activity_in));
    endrule

    function Maybe#(UInt#(TLog#(num_resources))) find_inactive_avoiding_location(
        Vector#(num_resources, Bool) inactive,
        Maybe#(Location) avoid_m
    );
        function Bool isTrue(Bool x) = x;
        if (!isValid(avoid_m)) begin
            return findIndex(isTrue, inactive);
        end else begin
            let avoid = avoid_m.Valid;
            Vector#(num_resources, Bool) mapped_valid = alloc_tracker.allMappedValid();
            function Bool candidateUnmapped(Integer i);
                let coords = unit_coords[i];
                return inactive[i] && !mapped_valid[i] && !(tpl_1(coords) == avoid.x && tpl_2(coords) == avoid.y);
            endfunction
            function Bool candidateMapped(Integer i);
                let coords = unit_coords[i];
                return inactive[i] && mapped_valid[i] && !(tpl_1(coords) == avoid.x && tpl_2(coords) == avoid.y);
            endfunction
            Vector#(num_resources, Bool) unmapped_v = genWith(candidateUnmapped);
            Vector#(num_resources, Bool) mapped_v = genWith(candidateMapped);
            let unmapped_res = findIndex(isTrue, unmapped_v);
            let mapped_res = findIndex(isTrue, mapped_v);
            return isValid(unmapped_res) ? unmapped_res : mapped_res;
        end
    endfunction

    // rule display_activity if (started);
    //     `DEBUG_SCHEDULER_DISPLAY(("Activity for compute type: ", fshow(my_compute_type), fshow(activity)));
    // endrule

    // rule display_current_mapping if (started);
    //     `DEBUG_SCHEDULER_DISPLAY(("Current resource mapping for compute type %s:", fshow(my_compute_type)));
    //     for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
    //         let mapped = presently_mapped[i];
    //         if (mapped matches tagged Valid .gpid) begin
    //             `DEBUG_SCHEDULER_DISPLAY(("  Slot %d: %s", i, fshow(gpid)));
    //         end else begin
    //             `DEBUG_SCHEDULER_DISPLAY(("  Slot %d: (unmapped)", i));
    //         end
    //     end
    // endrule

    // rule display_ready if (started);
    //     `DEBUG_SCHEDULER_DISPLAY(("Ready stacks for compute type %s: global_empty=%d", fshow(my_compute_type), !global_ready.notEmpty));
    //     for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
    //         `DEBUG_SCHEDULER_DISPLAY(("  per_resource_ready[%d] empty=%d", i, !per_resource_ready[i].notEmpty));
    //     end
    // endrule 

    // Location-aware scheduling with timestamp-based cross-stack priority.
    // Phase 1: find the best tagged candidate (most recent top among per-resource stacks of inactive resources).
    // Phase 2: find the global candidate (top of global stack, if an inactive resource is available).
    // Phase 3: compare timestamps and dispatch the more recent one.
    rule schedule_it if (started);
        let inactive = activity_tracker.allInactive();
        let all_tops = banked_stacks.allTopMaybe();

        // Phase 1: best tagged candidate (tree-reduced max-timestamp search across inactive resources)
        function SchedulerStackEntry getEntry(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry) p) = tpl_2(p);
        function UInt#(16) entryTs(SchedulerStackEntry e) = tpl_4(e);

        function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry)) mkTaggedCandidate(Integer i) =
            (inactive[i] && isValid(all_tops[i]))
                ? tagged Valid tuple2(fromInteger(i), validValue(all_tops[i]))
                : tagged Invalid;

        function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry)) maxByTimestamp(
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry)) a,
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry)) b
        ) = !isValid(a) ? b :
            !isValid(b) ? a :
            (entryTs(getEntry(validValue(a))) >= entryTs(getEntry(validValue(b)))) ? a : b;

        Vector#(num_resources, Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerStackEntry))) tagged_candidates = genWith(mkTaggedCandidate);
        let best_candidate = fold(maxByTimestamp, tagged_candidates);

        Maybe#(UInt#(TLog#(num_resources))) best_tagged_ri = tagged Invalid;
        UInt#(16) best_tagged_ts = 0;
        GlobalPortID best_tagged_node = ?;
        Bool best_tagged_needs_resp = ?;
        Maybe#(Location) best_tagged_req_loc = tagged Invalid;

        if (best_candidate matches tagged Valid .winner) begin
            SchedulerStackEntry win_entry = getEntry(winner);
            best_tagged_ri = tagged Valid tpl_1(winner);
            best_tagged_ts = entryTs(win_entry);
            best_tagged_node = tpl_1(win_entry);
            best_tagged_needs_resp = tpl_2(win_entry);
            best_tagged_req_loc = tpl_3(win_entry);
        end

        // Phase 2: global candidate
        Maybe#(UInt#(TLog#(num_resources))) global_target_ri = tagged Invalid;
        UInt#(16) global_ts = 0;
        GlobalPortID global_node = ?;
        Bool global_needs_resp = ?;
        Maybe#(Location) global_req_loc = tagged Invalid;

        if (banked_stacks.globalTopMaybe matches tagged Valid .entry) begin
            global_ts = tpl_4(entry);
            global_node = tpl_1(entry);
            global_needs_resp = tpl_2(entry);
            global_req_loc = tpl_3(entry);
            global_target_ri = find_inactive_avoiding_location(inactive, tpl_3(entry));
        end

        // Phase 3: compare and decide
        Bool use_global = False;
        Maybe#(UInt#(TLog#(num_resources))) chosen_ri = tagged Invalid;
        GlobalPortID next_node = ?;
        Bool needs_response = ?;
        Maybe#(Location) requestor_loc_m = tagged Invalid;

        if (isValid(global_target_ri) && isValid(best_tagged_ri)) begin
            if (global_ts > best_tagged_ts) begin
                use_global = True;
                chosen_ri = global_target_ri;
                next_node = global_node;
                needs_response = global_needs_resp;
                requestor_loc_m = global_req_loc;
            end else begin
                chosen_ri = best_tagged_ri;
                next_node = best_tagged_node;
                needs_response = best_tagged_needs_resp;
                requestor_loc_m = best_tagged_req_loc;
            end
        end else if (isValid(global_target_ri)) begin
            use_global = True;
            chosen_ri = global_target_ri;
            next_node = global_node;
            needs_response = global_needs_resp;
            requestor_loc_m = global_req_loc;
        end else if (isValid(best_tagged_ri)) begin
            chosen_ri = best_tagged_ri;
            next_node = best_tagged_node;
            needs_response = best_tagged_needs_resp;
            requestor_loc_m = best_tagged_req_loc;
        end

        // Phase 4: dispatch the winner
        if (chosen_ri matches tagged Valid .idx) begin
            // `DEBUG_SCHEDULER_DISPLAY(("chose ", idx, " as the inactive node in scheduler for compute type ", fshow(my_compute_type), " (use_global=", use_global, ")"));
            // `DEBUG_SCHEDULER_DISPLAY(("All nodes inactive: ", fshow(inactive)));
            // `DEBUG_SCHEDULER_DISPLAY(("Allocating the new node ", fshow(next_node)));
            // `DEBUG_SCHEDULER_DISPLAY(("Requestor location constraint: ", fshow(requestor_loc_m)));
            let coords = idToGlobalCoords(idx);

            let allocated = alloc_tracker.lookup(next_node);

            if (allocated matches tagged Valid .v) begin 
                activity_tracker.signalActivity(v);
                // `DEBUG_SCHEDULER_DISPLAY(("Node %d is already allocated", next_node));
                // `DEBUG_SCHEDULER_DISPLAY(("FATAL: This should not happen, since duplicate requests are filtered in the schedule_it phase."));
            end else begin
                Bool fifos_ready = startreading_to_preemption_table[0].notFull;
                for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                    fifos_ready = fifos_ready && requests_to_preemption_table[i].notFull;

                if (fifos_ready) begin
                    if (use_global) begin
                        banked_stacks.globalPop;
                    end else begin
                        banked_stacks.pop(idx);
                    end
                    marked_as_ready.upd(truncate(next_node.sid.id), False);

                    let cur_last_blocked = activity_tracker.getLastBlocked(idx);
                    let old_mapping = alloc_tracker.getMapping(idx);
                    alloc_tracker.setMapping(idx, tagged Valid next_node);
                    alloc_tracker.updateStreamToResource(truncate(next_node.sid.id), tagged Valid idx);
                    let next_config = configs.sub(truncate(next_node.sid.id));
                    `DEBUG_SCHEDULER_DISPLAY(("Next config: ", fshow(next_config)));
                    let old_is_blocked <- allocate[idx](next_config, cur_last_blocked);
                    let reason = activity_in[idx];

                    if (old_is_blocked != cur_last_blocked) begin 
                        `DEBUG_SCHEDULER_DISPLAY(("BLOCKED DOES NOT MATCH!"));
                        `DEBUG_SCHEDULER_DISPLAY(("Old is blocked: %d", old_is_blocked));
                        `DEBUG_SCHEDULER_DISPLAY(("Last blocked: %d", cur_last_blocked));
                    end 

                    let seen_as_blocked = old_is_blocked != 0 || pack(cur_last_blocked) != 0;

                    if (old_mapping matches tagged Valid .g) begin 
                        let v = g.sid;
                        invalidate_target.enq(GlobalPortID { sid: g.sid, pid: 0 });
                        blocked.upd(truncate(v.id), seen_as_blocked);
                        if (seen_as_blocked) begin 
                            `DEBUG_SCHEDULER_DISPLAY(("Prior node %d is seen as blocked", v.id));
                        end else begin 
                            `DEBUG_SCHEDULER_DISPLAY(("Prior node %d is seen as idling", v.id));
                        end 
                    end 

                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                        let node = next_node;
                        node.pid = fromInteger(i);
                        startreading_to_preemption_table[i].enq(tagged Tag_StartReading StartReading { request_id: node, x: coords.fst, y: coords.snd });
                    end

                    let sid_slot = truncate(next_node.sid.id);
                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                        if (pending_request[i].sub(sid_slot) matches tagged Valid .rq) begin
                            `DEBUG_SCHEDULER_DISPLAY(("Pending: forwarding buffered request for ", fshow(rq.request_id), " to (", coords.fst, ",", coords.snd, ")"));
                            request_dest[i].upd(sid_slot, tagged Valid Location { x: coords.fst, y: coords.snd });
                            requests_to_preemption_table[i].enq(SchedulerToPreemptionWithDest {
                                stp: tagged Tag_Request rq,
                                dest_x: coords.fst,
                                dest_y: coords.snd
                            });
                            pending_request[i].upd(sid_slot, tagged Invalid);
                        end
                    end

                    activity_tracker.signalNew(idx);
                end else begin 
                    `DEBUG_SCHEDULER_DISPLAY(("FIFOs to preemption table are full"));
                    `DEBUG_SCHEDULER_DISPLAY(("Cannot schedule node yet."));
                end
            end 
        end
    endrule

    (* descending_urgency = "handle_unblock, schedule_it" *)
    rule handle_unblock if (started &&& unblock_token_in.notEmpty &&& banked_stacks.allNotFull() &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == True);
        `DEBUG_SCHEDULER_DISPLAY(("Got unblock token from interconnect ", fshow(unblock_token_in.first), " for unit of type ", fshow(my_compute_type)));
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
    (* descending_urgency = "drain_stale_unblock, schedule_it" *)
    rule drain_stale_unblock if (started &&& unblock_token_in.notEmpty &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == False);
        `DEBUG_SCHEDULER_DISPLAY(("Draining stale unblock token ", fshow(unblock_token_in.first), " for unit of type ", fshow(my_compute_type), " (stream not marked as blocked)"));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = alloc_tracker.lookup3(x);
        if (still_mapped matches tagged Valid .v) begin
            activity_tracker.signalActivity3(v);
            `DEBUG_SCHEDULER_DISPLAY(("Stale unblock: node %d still mapped at slot %d, refreshing activity", x.sid.id, v));
        end
    endrule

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


    (* descending_urgency = "handle_unblock, handle_request" *)
    (* descending_urgency = "drain_stale_unblock, handle_request" *)
    (* descending_urgency = "handle_request, schedule_it" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY( ("Got new address request from interconnect ", fshow(request_from_ic.first), " for unit of type ", fshow(my_compute_type)) );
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
                    `DEBUG_SCHEDULER_DISPLAY(("Request: target ", fshow(id), " allocated at resource ", v));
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
                    `DEBUG_SCHEDULER_DISPLAY(("Request: target ", fshow(id), " not allocated, buffering"));
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid rq_type);
                    request_dest[id.pid].upd(sid_slot, tagged Invalid);
                    if (!is_ready &&& banked_stacks.allNotFull()) begin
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
                        `DEBUG_SCHEDULER_DISPLAY(("Terminate: routing to stored dest ", fshow(loc)));
                        request_from_ic.deq;
                        request_dest[id.pid].upd(sid_slot, tagged Invalid);
                        requests_to_preemption_table[id.pid].enq(SchedulerToPreemptionWithDest {
                            stp: tagged Tag_Terminate rq_type,
                            dest_x: loc.x,
                            dest_y: loc.y
                        });
                    end
                end else begin
                    `DEBUG_SCHEDULER_DISPLAY(("Terminate: no routing entry, killing pending for ", fshow(id)));
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Invalid);
                end
            end
        endcase
    endrule

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("Writing to id ", id, ": Instruction ", fshow(cfg)));
        configs.upd(id, cfg);
        blocked.upd(id, False);
        marked_as_ready.upd(id, is_ready);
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

    method Bool is_allocated(StreamID sid); 
        return alloc_tracker.isAllocated(sid);
    endmethod 

    method Bool is_finished();
        let inactive = activity_tracker.allInactive2();
        function Bool isTrue(Bool x) = x;
        return started &&& all(isTrue, inactive) &&& !banked_stacks.anyNotEmpty();
    endmethod 

endmodule
