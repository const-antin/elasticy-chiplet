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
endinterface

module mkScheduler#(
    FIFOF#(GlobalPortID) unblock_token_in, // This comes from compute units that received unblock tokens

    Vector#(num_resources, Reg#(NodeState)) activity_in, // Is a compute unit active rn? If no, why not?
    Vector#(num_resources, function ActionValue#(Bit#(NUM_PORTS)) configure(config_type s, Bit#(NUM_PORTS) blocked)) allocate, // Methods to change allocation on the compute units
    
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic, // Interconnect enqueues lookup requests here
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table, // Tag_Request/Tag_Terminate forwarding with destination, per port
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table, // Tag_StartReading, per port

    // Reg#(Maybe#(Entry)) response_to_ic, // This is where to route the packages to. This one has to be combinational on the other side!
    FIFOF#(GlobalPortID) invalidate_target, // This is where to route the packages to. This one has to be combinational on the other side!

    Integer unit_base_offset, // Global unit index offset for this compute type
    Integer num_resource_types, // Global interconnect width
    Integer num_x_resources_total, // Global interconnect width
    Integer num_x_for_this_type, // X dimension (count) of units for THIS compute type
    Integer unit_y_offset, // Y coordinate offset for this compute type (e.g., IO units start at y=1)

    ComputeType my_compute_type
) (Scheduler#(num_resources, num_slots, config_type)) provisos 
    (Add#(a__, TLog#(num_slots), 16), 
    Add#(b__, TLog#(num_resources), 32), 
    FShow#(config_type), 
    Bits#(config_type, c__), 
    HasStreamID#(config_type));

    // function Entry idxToGlobalEntry(StreamID sid, UInt#(TLog#(num_resources)) local_idx); 
    //     // Map linear local_idx across this compute type's grid using its per-type X dimension,
    //     // then embed into global coords using the compute-type stride and base offset.
    //     UInt#(32) li = extend(local_idx);
    //     UInt#(32) lx = li % fromInteger(num_x_for_this_type);
    //     UInt#(32) ly = li / fromInteger(num_x_for_this_type);
    //     UInt#(32) x_val = fromInteger(unit_base_offset) + fromInteger(num_resource_types) * lx;
    //     UInt#(32) y_val = ly;
    //     return Entry { 
    //         sid: sid, 
    //         x: unpack(resize(pack(x_val))), 
    //         y: unpack(resize(pack(y_val)))
    //     };
    // endfunction
// 
    function Tuple2#(XLoc, YLoc) idToGlobalCoords(UInt#(TLog#(num_resources)) idx);
        UInt#(32) li = extend(idx);
        UInt#(32) lx = li % fromInteger(num_x_for_this_type); // Column within this compute type (0 or 1)
        UInt#(32) ly = li / fromInteger(num_x_for_this_type); // Row (0, 1, or 2)
        UInt#(32) x_val = fromInteger(unit_base_offset) + fromInteger(num_resource_types) * lx;
        UInt#(32) y_val = fromInteger(unit_y_offset) + ly; // Add y_offset to account for units not starting at y=0
        return tuple2(unpack(resize(pack(x_val))), unpack(resize(pack(y_val))));
    endfunction
    
    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), config_type) configs <- mkRegFile(0, fromInteger(valueOf(num_slots)));
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFile(0, fromInteger(valueOf(num_slots)));
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFile(0, fromInteger(valueOf(num_slots)));

    // (node_to_schedule, needs_response_on_interconnect_bus, requestor_location_if_any)
    Stack#(num_slots, Tuple3#(GlobalPortID, Bool, Maybe#(Location))) ready <- mkStack(valueOf(num_slots));

    Reg#(Vector#(num_resources, Bit#(NUM_PORTS))) last_blocked <- mkReg(replicate(0));
    Reg#(Vector#(num_resources, Maybe#(GlobalPortID))) presently_mapped <- mkReg(replicate(tagged Invalid));

    Vector#(num_resources, PulseWire) next_activity <- replicateM(mkPulseWire);
    Reg#(Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE))) activity <- mkReg(replicate(0));

    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_new <- mkDWire(tagged Invalid);

    // Per-port routing table: maps SID slot -> destination where a Request was forwarded
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location))) request_dest
        <- replicateM(mkRegFile(0, fromInteger(valueOf(num_slots) - 1)));

    // Per-port pending buffer: maps SID slot -> buffered Request for unallocated targets
    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFile(0, fromInteger(valueOf(num_slots) - 1)));

    function is_zero(x) = x == 0;
    function find_inactive(x) = findIndex(is_zero, x);
    
    // If a requestor location is provided, avoid scheduling onto a resource at the same physical location.
    // Two-pass selection: prefer unmapped slots to avoid unnecessary evictions.
    function Maybe#(UInt#(TLog#(num_resources))) find_inactive_avoiding_location(
        Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE)) act,
        Maybe#(Location) avoid_m
    );
        if (!isValid(avoid_m)) begin
            return find_inactive(act);
        end else begin
            let avoid = avoid_m.Valid;
            Maybe#(UInt#(TLog#(num_resources))) unmapped_res = tagged Invalid;
            Maybe#(UInt#(TLog#(num_resources))) mapped_res   = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
                UInt#(TLog#(num_resources)) idx = fromInteger(i);
                let coords = idToGlobalCoords(idx);
                Bool same_loc = (coords.fst == avoid.x) && (coords.snd == avoid.y);
                if (act[idx] == 0 &&& !same_loc) begin
                    if (!isValid(presently_mapped[idx])) begin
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

    rule display_activity if (started);
        `DEBUG_SCHEDULER_DISPLAY(("Activity for compute type: ", fshow(my_compute_type), fshow(activity)));
    endrule

    rule display_current_mapping if (started);
        `DEBUG_SCHEDULER_DISPLAY(("Current resource mapping for compute type %s:", fshow(my_compute_type)));
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            let mapped = presently_mapped[i];
            if (mapped matches tagged Valid .gpid) begin
                `DEBUG_SCHEDULER_DISPLAY(("  Slot %d: %s", i, fshow(gpid)));
            end else begin
                `DEBUG_SCHEDULER_DISPLAY(("  Slot %d: (unmapped)", i));
            end
        end
    endrule

    rule display_ready if (started);
        `DEBUG_SCHEDULER_DISPLAY(("Next ready node for compute type %s: %s", fshow(my_compute_type), fshow(ready.top)));
    endrule 

    // (* fire_when_enabled *)  // Commented out due to scheduling conflicts
    rule schedule_it if (started &&&
        find_inactive_avoiding_location(activity, tpl_3(ready.top)) matches tagged Valid .idx
    );
        `DEBUG_SCHEDULER_DISPLAY(("chose %d as the inactive node in scheduler for compute type %s", idx, fshow(my_compute_type)));
        `DEBUG_SCHEDULER_DISPLAY(("All nodes: ", fshow(activity)));

        let entry = ready.top; // (next_node, needs_response, requestor_location_if_any)
        let next_node = tpl_1(entry);
        let needs_response = tpl_2(entry);
        let requestor_loc_m = tpl_3(entry);
        `DEBUG_SCHEDULER_DISPLAY(("Allocating the new node %s", fshow(next_node)));
        `DEBUG_SCHEDULER_DISPLAY(("Requestor location constraint: %s", fshow(requestor_loc_m)));
        let coords = idToGlobalCoords(idx);

        let allocated = findIndex(already_allocated(next_node), presently_mapped);

        if (allocated matches tagged Valid .v) begin 
            // Mark the node as utilized by updating activity
            next_activity[v].send();
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is already allocated", next_node));
            `DEBUG_SCHEDULER_DISPLAY(("FATAL: This should not happen, since duplicate requests are filtered in the schedule_it phase."));
        end else begin
            Bool fifos_ready = startreading_to_preemption_table[0].notFull;
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                fifos_ready = fifos_ready && requests_to_preemption_table[i].notFull;

            if (fifos_ready) begin
                ready.pop;
                marked_as_ready.upd(truncate(next_node.sid.id), False);

                presently_mapped[idx] <= tagged Valid next_node;
                let next_config = configs.sub(truncate(next_node.sid.id));
                `DEBUG_SCHEDULER_DISPLAY(("Next config: %s", fshow(next_config)));
                let old_is_blocked <- allocate[idx](next_config, last_blocked[idx]);
                let reason = activity_in[idx];

                if (old_is_blocked != last_blocked[idx]) begin 
                    `DEBUG_SCHEDULER_DISPLAY(("BLOCKED DOES NOT MATCH!"));
                    `DEBUG_SCHEDULER_DISPLAY(("Old is blocked: %d", old_is_blocked));
                    `DEBUG_SCHEDULER_DISPLAY(("Last blocked: %d", last_blocked[idx]));
                end 

                let seen_as_blocked = old_is_blocked != 0 || pack(last_blocked[idx]) != 0; // TODO: Check which one is sufficient

                if (presently_mapped[idx] matches tagged Valid .g) begin 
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
                        `DEBUG_SCHEDULER_DISPLAY(("Pending: forwarding buffered request for %s to (%d,%d)", fshow(rq.request_id), coords.fst, coords.snd));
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
            end else begin 
                `DEBUG_SCHEDULER_DISPLAY(("FIFOs to preemption table are full"));
                `DEBUG_SCHEDULER_DISPLAY(("Cannot schedule node yet."));
            end
        end 
    endrule

    (* descending_urgency = "handle_unblock, schedule_it" *)
    rule handle_unblock if (started &&& unblock_token_in.notEmpty &&& ready.notFull &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == True);
        `DEBUG_SCHEDULER_DISPLAY(("Got unblock token from interconnect %s for unit of type %s", fshow(unblock_token_in.first), fshow(my_compute_type)));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = findIndex(already_allocated(x), presently_mapped);
        if (still_mapped matches tagged Valid .v) begin
            // Stream is still running at its CU -- just refresh activity, don't reschedule
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is still mapped at slot %d, refreshing activity only", x.sid.id, v));
            next_activity[v].send();
        end else if (!marked_as_ready.sub(truncate(x.sid.id))) begin 
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is marked as ready", x.sid.id));
            marked_as_ready.upd(truncate(x.sid.id), True);
            ready.push(tuple3(x, False, tagged Invalid));
        end else begin 
            `DEBUG_SCHEDULER_DISPLAY(("Node %d is already marked as ready", x.sid.id));
        end 
        
        blocked.upd(truncate(x.sid.id), False);
        `DEBUG_SCHEDULER_DISPLAY(("Node %d is now unblocked", x.sid.id));
    endrule 

    (* descending_urgency = "handle_unblock, drain_stale_unblock" *)
    (* descending_urgency = "drain_stale_unblock, schedule_it" *)
    rule drain_stale_unblock if (started &&& unblock_token_in.notEmpty &&& unblock_token_in.first.sid.compute_type == my_compute_type &&& blocked.sub(truncate(unblock_token_in.first.sid.id)) == False);
        `DEBUG_SCHEDULER_DISPLAY(("Draining stale unblock token %s for unit of type %s (stream not marked as blocked)", fshow(unblock_token_in.first), fshow(my_compute_type)));
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        let still_mapped = findIndex(already_allocated(x), presently_mapped);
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
    (* descending_urgency = "schedule_it, handle_request" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY( ("Got new address request from interconnect %s for unit of type %s", fshow(request_from_ic.first), fshow(my_compute_type)) );
        let req_tup = request_from_ic.first;
        let requestor_loc = tpl_1(req_tup);
        let rq = tpl_2(req_tup);

        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                let allocated = findIndex(already_allocated(id), presently_mapped);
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
                    if (!is_ready &&& ready.notFull) begin
                        marked_as_ready.upd(truncate(id.sid.id), True);
                        ready.push(tuple3(id, True, tagged Valid requestor_loc));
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

    rule accept_active if (started);
        Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE)) new_activity = activity;
        Vector#(num_resources, Bit#(NUM_PORTS)) new_blocked = replicate(0);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(num_resources)); i = i + 1) begin 
            if (next_activity[i]) begin 
                new_activity[i] = activity[i] << 1 | 1;
            end else if (activity_in[i] == tagged Tag_Active) begin 
                // $display("Node %d is active", i);
                new_activity[i] = activity[i] << 1 | 1;
            end else if (w_new matches tagged Valid .v &&& extend(v) == i) begin 
                // $display("Node %d is being reallocated", i);
                new_activity[i] = activity[i] << 1 | 1;
            end  
            else begin 
                // $display("Node %d is inactive", i);
                new_activity[i] = activity[i] << 1 | 0;
                if (activity_in[i] matches tagged Tag_Blocked .blocked) begin 
                    new_blocked[i] = blocked;
                end 
            end
        end 
        // $display("Ready: ", fshow(ready.notEmpty));
        activity <= new_activity;
        last_blocked <= new_blocked;
    endrule

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("Writing to id %d: Instruction", id, fshow(cfg)));
        configs.upd(id, cfg);
        blocked.upd(id, False);
        marked_as_ready.upd(id, is_ready);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            request_dest[i].upd(id, tagged Invalid);
            pending_request[i].upd(id, tagged Invalid);
        end
        if (is_ready)
            ready.push(tuple3(GlobalPortID {sid: getStreamID(cfg), pid: 0}, False, tagged Invalid));
    endmethod

    method Action start();
        started <= True;
    endmethod 

    method Bool is_allocated(StreamID sid); 
        function Bool eq(StreamID x, Maybe#(GlobalPortID) y);
            Bool p = False;
            if (y matches tagged Valid .g) begin 
                let v = g.sid;
                p = x == v;
            end 
            return p;
        endfunction 

        return pack(map(eq(sid), presently_mapped)) > 0;
    endmethod 

    method Bool is_finished();
        return started &&& pack(activity) == 0 &&& !ready.notEmpty;
    endmethod 

endmodule