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

typedef 32 NO_CYCLES_IS_INACTIVE; // A node is marked as inactive if it does not indicate activity for this many cycles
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
    ComputeType my_compute_type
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
        Maybe#(UInt#(TLog#(num_resources))) res = tagged Invalid;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            let coords = idToGlobalCoords(fromInteger(i));
            if (!isValid(res) && coords.fst == loc.x && coords.snd == loc.y)
                res = tagged Valid fromInteger(i);
        end
        return res;
    endfunction

    FIFOF#(GlobalPortID) unblock_token_in <- mkFIFOF;
    Vector#(num_resources, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Tag_Idle));
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table <- replicateM(mkPipelineFIFOF);
    FIFOF#(GlobalPortID) invalidate_target <- mkPipelineFIFOF;
    Vector#(num_resources, FIFOF#(Tuple2#(config_type, Bit#(NUM_PORTS)))) requests_to_allocate <- replicateM(mkPipelineFIFOF);

    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), config_type) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location)) placements <- mkRegFileFull;

    // Per-resource ready stacks for location-tagged instructions
    // Entry: (node_id, needs_response, requestor_loc, ready_timestamp)
    Vector#(num_resources, Stack#(num_slots, SchedulerStackEntry)) per_resource_ready
        <- replicateM(mkSchedulerStack);

    // Global ready stack for untagged instructions
    Stack#(num_slots, SchedulerStackEntry) global_ready
        <- mkSchedulerStack;

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    // Reverse mapping: stream slot ID -> resource index where it's allocated (O(1) lookup)
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(UInt#(TLog#(num_resources)))) stream_to_resource <- mkRegFileFull;

    Vector#(num_resources, Reg#(Bit#(NUM_PORTS))) last_blocked <- replicateM(mkReg(0));
    Vector#(num_resources, Reg#(Maybe#(GlobalPortID))) presently_mapped <- replicateM(mkReg(tagged Invalid));

    Vector#(num_resources, PulseWire) next_activity <- replicateM(mkPulseWire);
    Vector#(num_resources, Reg#(UInt#(NO_CYCLES_IS_INACTIVE))) activity <- replicateM(mkReg(0));

    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_new <- mkDWire(tagged Invalid);

    Reg#(Bool) candidate_valid <- mkReg(False);
    Reg#(UInt#(TLog#(num_resources))) candidate_idx <- mkReg(0);
    Reg#(Bool) candidate_use_global <- mkReg(False);

    // Per-port routing table: maps SID slot -> destination where a Request was forwarded
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location))) request_dest
        <- replicateM(mkRegFileFull);

    // Per-port pending buffer: maps SID slot -> buffered Request for unallocated targets
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    function Maybe#(UInt#(TLog#(num_resources))) find_inactive();
        Maybe#(UInt#(TLog#(num_resources))) res = tagged Invalid;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            if (!isValid(res) && activity[i] == 0)
                res = tagged Valid fromInteger(i);
        end
        return res;
    endfunction

    function Maybe#(UInt#(TLog#(num_resources))) find_inactive_avoiding_location(
        Maybe#(Location) avoid_m
    );
        if (!isValid(avoid_m)) begin
            return find_inactive();
        end else begin
            let avoid = avoid_m.Valid;
            Maybe#(UInt#(TLog#(num_resources))) unmapped_res = tagged Invalid;
            Maybe#(UInt#(TLog#(num_resources))) mapped_res   = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                UInt#(TLog#(num_resources)) idx = fromInteger(i);
                let coords = idToGlobalCoords(idx);
                Bool same_loc = (coords.fst == avoid.x) && (coords.snd == avoid.y);
                if (activity[i] == 0 &&& !same_loc) begin
                    if (!isValid(presently_mapped[i])) begin
                        if (!isValid(unmapped_res))
                            unmapped_res = tagged Valid idx;
                    end else begin
                        if (!isValid(mapped_res))
                            mapped_res = tagged Valid idx;
                    end
                end
            end
            return isValid(unmapped_res) ? unmapped_res : mapped_res;
        end
    endfunction

    function Bool already_allocated(GlobalPortID id, Maybe#(GlobalPortID) mapped) = isValid(mapped) &&& mapped.Valid.sid == id.sid;
    function Maybe#(UInt#(TLog#(num_resources))) lookup_allocation(GlobalPortID id);
        let raw = stream_to_resource.sub(truncate(id.sid.id));
        if (raw matches tagged Valid .ri) begin
            Maybe#(GlobalPortID) pm = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                if (ri == fromInteger(i)) pm = presently_mapped[i];
            if (pm matches tagged Valid .mapped &&& mapped.sid == id.sid)
                return tagged Valid ri;
            else
                return tagged Invalid;
        end else
            return tagged Invalid;
    endfunction

    function Bool all_stacks_not_full();
        Bool ok = global_ready.notFull;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ok = ok && per_resource_ready[i].notFull;
        return ok;
    endfunction

    function Bool any_stack_not_empty();
        Bool ne = global_ready.notEmpty;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ne = ne || per_resource_ready[i].notEmpty;
        return ne;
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

    // Pipeline stage 1: find the best scheduling candidate.
    // Scans all per-resource stacks and the global stack, picks the winner,
    // and stores the result in pipeline registers for dispatch_candidate.
    rule find_candidate if (started && !candidate_valid);
        Maybe#(UInt#(TLog#(num_resources))) best_tagged_ri = tagged Invalid;
        UInt#(16) best_tagged_ts = 0;

        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            if (activity[i] == 0) begin
                if (per_resource_ready[i].topMaybe matches tagged Valid .entry) begin
                    let ts = tpl_4(entry);
                    if (!isValid(best_tagged_ri) || ts > best_tagged_ts) begin
                        best_tagged_ri = tagged Valid fromInteger(i);
                        best_tagged_ts = ts;
                    end
                end
            end
        end

        Maybe#(UInt#(TLog#(num_resources))) global_target_ri = tagged Invalid;
        UInt#(16) global_ts = 0;

        if (global_ready.topMaybe matches tagged Valid .entry) begin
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

    // Pipeline stage 2: dispatch the candidate found by find_candidate.
    // Re-reads the stack top to get current entry data, then performs
    // all scheduling actions (pop, allocate, route).
    (* descending_urgency = "dispatch_candidate, find_candidate" *)
    rule dispatch_candidate if (started && candidate_valid);
        let idx = candidate_idx;
        let use_global = candidate_use_global;

        Maybe#(SchedulerStackEntry) entry_m = tagged Invalid;
        if (use_global)
            entry_m = global_ready.topMaybe;
        else begin
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                if (idx == fromInteger(i))
                    entry_m = per_resource_ready[i].topMaybe;
            end
        end

        if (entry_m matches tagged Valid .entry) begin
            let next_node = tpl_1(entry);
            let coords = idToGlobalCoords(idx);
            let allocated = lookup_allocation(next_node);

            if (allocated matches tagged Valid .v) begin
                next_activity[v].send();
            end else begin
                Bool fifos_ready = startreading_to_preemption_table[0].notFull;
                for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                    fifos_ready = fifos_ready && requests_to_preemption_table[i].notFull;
                for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                    fifos_ready = fifos_ready && requests_to_allocate[i].notFull;

                if (fifos_ready) begin
                    if (use_global) begin
                        global_ready.pop;
                    end else begin
                        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                            if (idx == fromInteger(i))
                                per_resource_ready[i].pop;
                        end
                    end
                    marked_as_ready.upd(truncate(next_node.sid.id), False);

                    Maybe#(GlobalPortID) old_mapped = tagged Invalid;
                    for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                        if (idx == fromInteger(i)) old_mapped = presently_mapped[i];
                    for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                        if (idx == fromInteger(i)) presently_mapped[i] <= tagged Valid next_node;
                    stream_to_resource.upd(truncate(next_node.sid.id), tagged Valid idx);
                    let next_config = configs.sub(truncate(next_node.sid.id));
                    requests_to_allocate[idx].enq(tuple2(next_config, last_blocked[idx]));

                    let seen_as_blocked = pack(last_blocked[idx]) != 0;

                    if (old_mapped matches tagged Valid .g) begin
                        let v = g.sid;
                        invalidate_target.enq(GlobalPortID { sid: g.sid, pid: 0 });
                        blocked.upd(truncate(v.id), seen_as_blocked);
                    end

                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                        let node = next_node;
                        node.pid = fromInteger(i);
                        startreading_to_preemption_table[i].enq(tagged Tag_StartReading StartReading { request_id: node, x: coords.fst, y: coords.snd });
                    end

                    let sid_slot = truncate(next_node.sid.id);
                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                        if (pending_request[i].sub(sid_slot) matches tagged Valid .rq) begin
                            request_dest[i].upd(sid_slot, tagged Valid Location { x: coords.fst, y: coords.snd });
                            requests_to_preemption_table[i].enq(SchedulerToPreemptionWithDest {
                                stp: tagged Tag_Request rq,
                                dest_x: coords.fst,
                                dest_y: coords.snd
                            });
                            pending_request[i].upd(sid_slot, tagged Invalid);
                        end
                    end

                    w_new <= tagged Valid idx;
                end
            end
        end

        candidate_valid <= False;
    endrule

    (* descending_urgency = "handle_unblock, find_candidate" *)
    rule handle_unblock if (started &&& unblock_token_in.notEmpty &&& all_stacks_not_full() &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == True);
        `DEBUG_SCHEDULER_DISPLAY(("Got unblock token from interconnect %s for unit of type %s", fshow(unblock_token_in.first), fshow(my_compute_type)));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = lookup_allocation(x);
        if (still_mapped matches tagged Valid .v) begin
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is still mapped at slot %d, refreshing activity only", x.sid.id, v));
            next_activity[v].send();
        end else if (!marked_as_ready.sub(truncate(x.sid.id))) begin 
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is marked as ready", x.sid.id));
            marked_as_ready.upd(truncate(x.sid.id), True);
            let placement = placements.sub(truncate(x.sid.id));
            let entry = tuple4(x, False, tagged Invalid, ready_counter);
            ready_counter <= ready_counter + 1;
            if (placement matches tagged Valid .loc) begin
                let maybe_ri = locationToResourceIdx(loc);
                if (maybe_ri matches tagged Valid .ri) begin
                    for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                        if (ri == fromInteger(i))
                            per_resource_ready[i].push(entry);
                    end
                end else begin
                    global_ready.push(entry);
                end
            end else begin
                global_ready.push(entry);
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
        let still_mapped = lookup_allocation(x);
        if (still_mapped matches tagged Valid .v) begin
            next_activity[v].send();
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
    (* descending_urgency = "handle_request, find_candidate" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY( ("Got new address request from interconnect %s for unit of type %s", fshow(request_from_ic.first), fshow(my_compute_type)) );
        let req_tup = request_from_ic.first;
        let requestor_loc = tpl_1(req_tup);
        let rq = tpl_2(req_tup);

        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                let allocated = lookup_allocation(id);
                let is_ready = marked_as_ready.sub(truncate(id.sid.id));
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);

                if (allocated matches tagged Valid .v) begin
                    next_activity[v].send();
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
                                for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                                    if (ri == fromInteger(i))
                                        per_resource_ready[i].push(entry);
                                end
                            end else begin
                                global_ready.push(entry);
                            end
                        end else begin
                            global_ready.push(entry);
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

    (* descending_urgency = "dispatch_candidate, handle_unblock" *)
    (* descending_urgency = "dispatch_candidate, drain_stale_unblock" *)
    (* descending_urgency = "dispatch_candidate, handle_request" *)

    rule accept_active if (started);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            if (next_activity[i]) begin
                activity[i] <= activity[i] << 1 | 1;
                last_blocked[i] <= 0;
            end else if (activity_in[i] == tagged Tag_Active) begin
                activity[i] <= activity[i] << 1 | 1;
                last_blocked[i] <= 0;
            end else if (w_new matches tagged Valid .v &&& v == fromInteger(i)) begin
                activity[i] <= activity[i] << 1 | 1;
                last_blocked[i] <= 0;
            end else begin
                activity[i] <= activity[i] << 1;
                if (activity_in[i] matches tagged Tag_Blocked .b)
                    last_blocked[i] <= b;
                else
                    last_blocked[i] <= 0;
            end
        end
    endrule

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("Writing to id %d: Instruction", id, fshow(cfg)));
        configs.upd(id, cfg);
        blocked.upd(id, False);
        marked_as_ready.upd(id, is_ready);
        stream_to_resource.upd(id, tagged Invalid);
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
                    for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                        if (ri == fromInteger(i))
                            per_resource_ready[i].push(entry);
                    end
                end else begin
                    global_ready.push(entry);
                end
            end else begin
                global_ready.push(entry);
            end
        end
    endmethod

    method Action start();
        started <= True;
    endmethod 

    method Bool is_allocated(StreamID sid);
        let raw = stream_to_resource.sub(truncate(sid.id));
        if (raw matches tagged Valid .ri) begin
            Maybe#(GlobalPortID) pm = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                if (ri == fromInteger(i)) pm = presently_mapped[i];
            if (pm matches tagged Valid .mapped &&& mapped.sid == sid)
                return True;
            else
                return False;
        end else
            return False;
    endmethod

    method Bool is_finished();
        Bool all_inactive = True;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            all_inactive = all_inactive && (activity[i] == 0);
        return started && all_inactive && !any_stack_not_empty();
    endmethod 

    interface unblock_token_in_fifo = unblock_token_in;
    interface activity_in_registers = activity_in;
    interface request_from_ic_fifo = request_from_ic;
    interface requests_to_preemption_table_fifos = requests_to_preemption_table;
    interface startreading_to_preemption_table_fifos = startreading_to_preemption_table;
    interface invalidate_target_fifo = invalidate_target;
    interface requests_to_allocate_fifos = requests_to_allocate;

endmodule
