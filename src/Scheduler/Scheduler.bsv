import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import RegFile::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import InterconnectTypes::*;
import DReg::*;
import Configs::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_SCHEDULER 1

`define DEBUG_SCHEDULER_DISPLAY(args) (`DEBUG_SCHEDULER != 0 ? $display args : noAction)

interface Done;
    method Action put_done();
endinterface 

typedef Tuple3#(GlobalPortID, UInt#(16), OrderIndex) SchedulerReadyEntry;

typedef 8 MAX_ORDER_WAITING;

interface Scheduler#(numeric type num_resources, numeric type num_slots, type config_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_finished;

    interface Vector#(num_resources, Done) dones;
    method ActionValue#(DataWithTarget) to_fabric();
    method Action put_request(Tuple2#(Location, RequestChannel) rq);
endinterface

// Variant that accepts pre-built (potentially synthesized) sub-modules.
// x_off/y_off shift this scheduler's resources into the larger absolute coordinate
// grid: reconfig destinations are emitted at (local coords + offset), and incoming
// absolute target locations are mapped back to local resource indices (loc - offset).
module mkSchedulerCore#(
    UInt#(32) x_off,
    UInt#(32) y_off,
    function Tuple2#(XLoc, YLoc) unit_coords(UInt#(TLog#(num_resources)) idx),
    function UInt#(TLog#(num_resources)) coord_to_idx(Location loc),
    ComputeType my_compute_type
) (Scheduler#(num_resources, num_slots, config_type)) provisos
    (Add#(a__, TLog#(num_slots), 16),
     Add#(b__, TLog#(num_resources), 32),
     FShow#(config_type),
     Bits#(config_type, c__),
     Bits#(Maybe#(config_type), mb__),
     Bits#(GlobalPortID, gp_sz),
     Eq#(StreamID),
     HasStreamID#(config_type),
     HasPlacement#(config_type),
     HasOrderIndex#(config_type),
     ToReconfigurableAnyConfig#(config_type),
     Add#(1, d__, num_resources),
     Add#(1, e__, num_slots));

    FIFOF#(DataWithTarget) to_fabric_fifo <- mkFIFOF;

    Vector#(num_resources, FIFOF#(SchedulerReadyEntry)) ready_fifos <- replicateM(mkSizedFIFOF(valueOf(5)));

    function Tuple2#(XLoc, YLoc) idToGlobalCoords(UInt#(TLog#(num_resources)) idx);
        let c = unit_coords(idx);
        return tuple2(tpl_1(c) + truncate(x_off), tpl_2(c) + truncate(y_off));
    endfunction

    function UInt#(TLog#(num_resources)) locationToResourceIdx(Location loc);
        // Incoming target locations are absolute; map back into this chip's local frame.
        Location local_loc = Location { x: loc.x - truncate(x_off), y: loc.y - truncate(y_off) };
        return coord_to_idx(local_loc);
    endfunction

    function Vector#(MaxReconfigFragments, ChannelMessage) splitConfigToFrags(config_type cfg);
        let gpid = GlobalPortID { sid: getStreamID(cfg), pid: 0 };
        return splitReconfigToFragments(toReconfigurableAnyConfig(cfg), gpid);
    endfunction

    function DataWithTarget packRequest(RequestType rq, XLoc dx, YLoc dy);
        return DataWithTarget {
            x: dx, y: dy,
            data: pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq.location,
                    ctr: rq.ctr,
                    requester_port: rq.requester_port,
                    target_location: rq.target_location },
                id: rq.request_id
            })
        };
    endfunction

    Reg#(Bool) started <- mkReg(False);

    Reg#(Vector#(num_resources, Maybe#(StreamID))) presently_mapped <- mkReg(replicate(tagged Invalid));

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;

    RegFile#(UInt#(TLog#(num_slots)), Maybe#(config_type)) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;

    Vector#(num_resources, Reg#(Bool)) resource_busy <- replicateM(mkReg(False));

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    FIFOF#(DataWithTarget) pending_flush_fifo <- mkSizedFIFOF(valueOf(NUM_PORTS));

    // State machine for flushing pending requests one port at a time after scheduling.
    // Stores (resource_idx, sid_slot, next_port_to_check).
    Reg#(Maybe#(Tuple3#(UInt#(TLog#(num_resources)), UInt#(TLog#(num_slots)), UInt#(TLog#(NUM_PORTS))))) flush_state <- mkReg(tagged Invalid);

    // Multi-fragment reconfig emission state.
    Reg#(Bool) sched_frag_pending <- mkReg(False);
    Reg#(UInt#(8)) sched_frag_idx <- mkReg(0);
    Reg#(Vector#(MaxReconfigFragments, ChannelMessage)) sched_frag_buf <- mkRegU;
    Reg#(XLoc) sched_frag_dx <- mkRegU;
    Reg#(YLoc) sched_frag_dy <- mkRegU;
    // Pending flush_state to apply when the last fragment is enqueued.
    Reg#(Maybe#(Tuple2#(UInt#(TLog#(num_resources)), UInt#(TLog#(num_slots))))) sched_frag_flush <- mkReg(tagged Invalid);

    // Per-slot order index (0 = unconstrained). Written at config time.
    RegFile#(UInt#(TLog#(num_slots)), OrderIndex) sid_order_index <- mkRegFileFull;

    // Per-resource: highest order level that has been scheduled so far.
    Vector#(num_resources, Reg#(OrderIndex)) resource_order_level <- replicateM(mkReg(0));

    // Per-resource buffer for entries waiting on ordering constraints.
    Vector#(num_resources, Vector#(MAX_ORDER_WAITING, Reg#(Maybe#(SchedulerReadyEntry)))) order_waiting
        <- replicateM(replicateM(mkReg(tagged Invalid)));

    // State machine for promoting entries from order_waiting after order level advances.
    // Stores (resource_idx, scan_idx).
    Reg#(Maybe#(Tuple2#(UInt#(TLog#(num_resources)), UInt#(TLog#(MAX_ORDER_WAITING))))) promote_state <- mkReg(tagged Invalid);

    Reg#(UInt#(16)) order_waiting_count <- mkReg(0);

    Vector#(num_resources, Reg#(Maybe#(UInt#(TLog#(MAX_ORDER_WAITING))))) free_order_slot
        <- replicateM(mkReg(tagged Invalid));

    // Pipeline between choose (max timestamp) and schedule: avoids one monolithic rule; wires use fixed-width / Bits types only.
    Wire#(Bool) w_has_ready_pick <- mkWire;
    Wire#(UInt#(32)) w_pick_ri32 <- mkWire;
    Wire#(Bit#(gp_sz)) w_pick_gpid_bits <- mkWire;
    Wire#(OrderIndex) w_pick_order_idx <- mkWire;

    function Vector#(num_resources, Bool) allIdle();
        function Bool idleAt(Integer i_);
            UInt#(TLog#(num_resources)) i = fromInteger(i_);
            return !resource_busy[i];
        endfunction
        return genWith(idleAt);
    endfunction

    function Maybe#(UInt#(TLog#(num_resources))) findMappedResourceIdx(
            StreamID sid,
            Vector#(num_resources, Maybe#(StreamID)) vm);
        Maybe#(UInt#(TLog#(num_resources))) out = tagged Invalid;
        for (Integer k = 0; k < valueOf(num_resources); k = k + 1) begin
            UInt#(TLog#(num_resources)) ki = fromInteger(k);
            if (vm[ki] matches tagged Valid .s &&& s == sid)
                out = tagged Valid ki;
        end
        return out;
    endfunction

    function Bool order_eligible(UInt#(TLog#(num_resources)) ri, OrderIndex z);
        return (z == 0) || (z <= resource_order_level[ri]);
    endfunction

    function Bool is_free_slot(Maybe#(SchedulerReadyEntry) x) = !isValid(x);

    rule compute_free_order_slots;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            free_order_slot[i] <= findIndex(is_free_slot, readVReg(order_waiting[i]));
    endrule

    function Bool fifo_not_empty(FIFOF#(Bool) f) = f.notEmpty;

    function UInt#(16) entryTs(SchedulerReadyEntry e) = tpl_2(e);
    function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) maxByTimestamp(
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) a,
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) b
        ) = !isValid(a) ? b :
            !isValid(b) ? a :
            (entryTs(tpl_2(validValue(a))) >= entryTs(tpl_2(validValue(b)))) ? a : b;

    function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) mkTaggedCandidateIdle(
            Vector#(num_resources, Bool) idle,
            Integer i_);
        UInt#(TLog#(num_resources)) i = fromInteger(i_);
        if (idle[i] && ready_fifos[i].notEmpty) begin
            let entry = ready_fifos[i].first;
            let z = tpl_3(entry);
            return order_eligible(i, z)
                ? tagged Valid tuple2(i, entry)
                : tagged Invalid;
        end else
            return tagged Invalid;
    endfunction

    rule drain_pending_flush if (pending_flush_fifo.notEmpty);
        to_fabric_fifo.enq(pending_flush_fifo.first);
        pending_flush_fifo.deq;
    endrule

    (* descending_urgency = "choose_ready_winner, schedule_execute" *)
    rule choose_ready_winner if (started &&& !isValid(flush_state) &&& !isValid(promote_state));
        let idle = allIdle();
        function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) mkTC(Integer ii);
            return mkTaggedCandidateIdle(idle, ii);
        endfunction
        Vector#(num_resources, Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry))) tagged_candidates =
            genWith(mkTC);
        let best_candidate = fold(maxByTimestamp, tagged_candidates);
        if (best_candidate matches tagged Valid .winner) begin
            UInt#(32) ri32 = unpack(zeroExtend(pack(tpl_1(winner))));
            SchedulerReadyEntry sre = tpl_2(winner);
            w_pick_ri32 <= ri32;
            w_pick_gpid_bits <= pack(tpl_1(sre));
            w_pick_order_idx <= tpl_3(sre);
            w_has_ready_pick <= True;
        end else begin
            w_has_ready_pick <= False;
        end
    endrule

    (* descending_urgency = "flush_pending_requests, schedule_execute" *)
    rule schedule_execute if (started &&& !isValid(flush_state) &&& !isValid(promote_state) &&& !sched_frag_pending &&& w_has_ready_pick);
        UInt#(TLog#(num_resources)) idx = truncate(w_pick_ri32);
        GlobalPortID next_node = unpack(w_pick_gpid_bits);
        let allocated = findMappedResourceIdx(next_node.sid, presently_mapped);
        if (allocated matches tagged Valid .v) begin
            // The winning ready entry refers to a node that is already mapped (e.g. a
            // duplicate/late request for a shared consumer reached from multiple ports, or a
            // node that has already run). Drop the stale entry -- if we leave it in the ready
            // FIFO it never dispatches, so is_finished (which requires all ready FIFOs empty)
            // can never assert and the whole program hangs after all data has drained.
            ready_fifos[idx].deq;
            `DEBUG_SCHEDULER_DISPLAY(("schedule_execute: node already allocated, dropping stale ready entry ", fshow(next_node)));
        end else begin
            let sid_id = next_node.sid.id;
            case (configs.sub(truncate(sid_id))) matches
                tagged Valid .next_config: begin
                    ready_fifos[idx].deq;
                    marked_as_ready.upd(truncate(sid_id), False);
                    let new_presently_mapped = presently_mapped;
                    new_presently_mapped[idx] = tagged Valid (next_node.sid);
                    presently_mapped <= new_presently_mapped;
                    `DEBUG_SCHEDULER_DISPLAY(("Next config: ", fshow(next_config)));
                    // Set up multi-fragment burst (replaces single-shot enqueue).
                    sched_frag_buf <= splitConfigToFrags(next_config);
                    sched_frag_dx <= tpl_1(idToGlobalCoords(idx));
                    sched_frag_dy <= tpl_2(idToGlobalCoords(idx));
                    sched_frag_idx <= 0;
                    sched_frag_pending <= True;
                    resource_busy[idx] <= True;
                    UInt#(TLog#(num_slots)) sid_slot = truncate(sid_id);
                    // Defer flush_state until the last fragment is enqueued, so
                    // flush_pending_requests cannot interleave Tag_Requests in
                    // the middle of the fragment burst.
                    sched_frag_flush <= tagged Valid tuple2(idx, sid_slot);

                    let z = w_pick_order_idx;
                    if (z >= resource_order_level[idx]) begin
                        resource_order_level[idx] <= z + 1;
                        promote_state <= tagged Valid tuple2(idx, 0);
                        `DEBUG_SCHEDULER_DISPLAY(("schedule_execute: advancing order level on resource ", idx, " to ", z + 1));
                    end
                end
                tagged Invalid: begin
                    `DEBUG_SCHEDULER_DISPLAY(("FATAL: schedule with Invalid config slot ", sid_id));
                end
            endcase
        end
    endrule

    rule push_reconfig_frag if (sched_frag_pending);
        let frag = sched_frag_buf[sched_frag_idx];
        to_fabric_fifo.enq(DataWithTarget {
            x: sched_frag_dx,
            y: sched_frag_dy,
            data: pack(frag)
        });
        if (sched_frag_idx + 1 == fromInteger(valueOf(MaxReconfigFragments))) begin
            sched_frag_pending <= False;
            sched_frag_idx <= 0;
            // Promote the pending flush request now that the burst is complete.
            if (sched_frag_flush matches tagged Valid .f)
                flush_state <= tagged Valid tuple3(tpl_1(f), tpl_2(f), 0);
            sched_frag_flush <= tagged Invalid;
        end else
            sched_frag_idx <= sched_frag_idx + 1;
    endrule

    rule flush_pending_requests if (flush_state matches tagged Valid .fs);
        let ri = tpl_1(fs);
        let slot = tpl_2(fs);
        let port = tpl_3(fs);

        if (pending_request[port].sub(slot) matches tagged Valid .rq) begin
            // Forward to the target location carried in the buffered request.
            `DEBUG_SCHEDULER_DISPLAY(("flush_pending: forwarding buffered request port ", port, " to (", rq.target_location.x, ",", rq.target_location.y, ")"));
            pending_flush_fifo.enq(packRequest(rq, rq.target_location.x, rq.target_location.y));
            pending_request[port].upd(slot, tagged Invalid);
        end

        if (port == fromInteger(valueOf(NUM_PORTS) - 1))
            flush_state <= tagged Invalid;
        else
            flush_state <= tagged Valid tuple3(ri, slot, port + 1);
    endrule

    rule promote_order_waiting if (promote_state matches tagged Valid .ps &&& !isValid(flush_state));
        let ri = tpl_1(ps);
        let scan_idx = tpl_2(ps);

        if (order_waiting[ri][scan_idx] matches tagged Valid .sre) begin
            let z = tpl_3(sre);
            if (order_eligible(ri, z) && ready_fifos[ri].notFull) begin
                ready_fifos[ri].enq(sre);
                order_waiting[ri][scan_idx] <= tagged Invalid;
                order_waiting_count <= order_waiting_count - 1;
                `DEBUG_SCHEDULER_DISPLAY(("promote_order_waiting: promoted SID ", tpl_1(sre).sid.id, " on resource ", ri));
            end
        end

        if (scan_idx == fromInteger(valueOf(MAX_ORDER_WAITING) - 1))
            promote_state <= tagged Invalid;
        else
            promote_state <= tagged Valid tuple2(ri, scan_idx + 1);
    endrule

    function Bool is_for_me(RequestChannel rq);
        case (rq) matches
            tagged Tag_Request .r: return r.request_id.sid.compute_type == my_compute_type;
            default: return False;
        endcase
    endfunction

    (* descending_urgency = "flush_pending_requests, schedule_execute" *)
    (* descending_urgency = "drain_pending_flush, handle_request" *)
    (* descending_urgency = "handle_request, schedule_execute" *)
    (* descending_urgency = "promote_order_waiting, handle_request" *)
    (* descending_urgency = "handle_request, compute_free_order_slots" *)
    (* descending_urgency = "push_reconfig_frag, handle_request" *)
    rule handle_request if (started &&& !sched_frag_pending &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY(("handle_request ", fshow(request_from_ic.first)));
        let req_tup = request_from_ic.first;
        let rq = tpl_2(req_tup);

        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                let allocated = findMappedResourceIdx(id.sid, presently_mapped);
                let is_ready = marked_as_ready.sub(truncate(id.sid.id));
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);

                if (allocated matches tagged Valid .v) begin
                    if (to_fabric_fifo.notFull) begin
                        request_from_ic.deq;
                        // Route to the target location carried in the request (from the requester's config target).
                        to_fabric_fifo.enq(packRequest(rq_type, rq_type.target_location.x, rq_type.target_location.y));
                    end
                end else begin
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid rq_type);
                    if (!is_ready) begin
                        marked_as_ready.upd(truncate(id.sid.id), True);
                        let z = sid_order_index.sub(sid_slot);
                        let entry = tuple3(id, ready_counter, z);
                        ready_counter <= ready_counter + 1;
                        // Target location comes from the request (the requester's config target).
                        let ri = locationToResourceIdx(rq_type.target_location);
                        if (order_eligible(ri, z)) begin
                            if (ready_fifos[ri].notFull)
                                ready_fifos[ri].enq(entry);
                        end else begin
                            if (free_order_slot[ri] matches tagged Valid .j) begin
                                order_waiting[ri][j] <= tagged Valid entry;
                                order_waiting_count <= order_waiting_count + 1;
                                `DEBUG_SCHEDULER_DISPLAY(("handle_request: SID ", id.sid.id, " order-blocked on resource ", ri, ", buffered in order_waiting[", j, "]"));
                            end else
                                `DEBUG_SCHEDULER_DISPLAY(("FATAL: order_waiting full for resource ", ri));
                        end
                    end
                end
            end
            default: begin
                request_from_ic.deq;
            end
        endcase
    endrule

    function Done create_done(Integer i_);
        return interface Done;
            method Action put_done();
                resource_busy[fromInteger(i_)] <= False;
            endmethod
        endinterface;
    endfunction

    function Bool not_done(FIFOF#(SchedulerReadyEntry) f) = f.notEmpty;

`ifndef SYNTHESIS
    // Periodic breakdown of why a scheduler is not yet finished. Fires while started but
    // not finished, so a stuck ready entry / order_waiting / promote_state shows up in the
    // log with the owning chip offset and compute type -- the fast way to localize a hang
    // after all data has drained.
    Reg#(UInt#(32)) dbg_fin_ctr <- mkReg(0);
    rule dbg_not_finished if (started);
        dbg_fin_ctr <= dbg_fin_ctr + 1;
        Bit#(num_resources) busy_bits = pack(readVReg(resource_busy));
        Bit#(num_resources) ready_ne  = pack(map(not_done, ready_fifos));
        Bool fin = (busy_bits == 0) && (ready_ne == 0)
                   && (order_waiting_count == 0) && !isValid(promote_state);
        if (!fin && pack(dbg_fin_ctr)[9:0] == 0)
            $display("SCHED_NOTFIN ct=", fshow(my_compute_type),
                     " off=(%0d,%0d) busy=%b readyNE=%b ow=%0d promote=%0d",
                     x_off, y_off, busy_bits, ready_ne, order_waiting_count,
                     isValid(promote_state) ? 1 : 0);
    endrule
`endif

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("write_config id ", id, " ", fshow(cfg)));
        configs.upd(id, tagged Valid cfg);
        marked_as_ready.upd(id, is_ready);
        let placement = getPlacement(cfg);
        let z = getOrderIndex(cfg);
        sid_order_index.upd(id, z);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            pending_request[i].upd(id, tagged Invalid);
        if (is_ready) begin
            let gpid = GlobalPortID { sid: getStreamID(cfg), pid: 0 };
            let entry = tuple3(gpid, ready_counter, z);
            ready_counter <= ready_counter + 1;
            if (placement matches tagged Valid .loc) begin
                let ri = locationToResourceIdx(loc);
                if (order_eligible(ri, z)) begin
                    if (ready_fifos[ri].notFull)
                        ready_fifos[ri].enq(entry);
                end else begin
                    if (free_order_slot[ri] matches tagged Valid .j) begin
                        order_waiting[ri][j] <= tagged Valid entry;
                        order_waiting_count <= order_waiting_count + 1;
                    end
                end
            end
        end
    endmethod

    method Action start();
        started <= True;
    endmethod

    method Bool is_finished();
        function Bool isFalse(Bool x) = !x;
        return started
            &&& all(isFalse, readVReg(resource_busy))
            &&& pack(map(not_done, ready_fifos)) == 0
            &&& order_waiting_count == 0
            &&& !isValid(promote_state);
    endmethod
    method ActionValue#(DataWithTarget) to_fabric();
        to_fabric_fifo.deq;
        return to_fabric_fifo.first;
    endmethod

    method Action put_request(Tuple2#(Location, RequestChannel) rq);
        request_from_ic.enq(rq);
    endmethod

    interface dones = genWith(create_done);

endmodule