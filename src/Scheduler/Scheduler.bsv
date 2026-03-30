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
import HandshakeTypes::*;
import SchedulerReadyFIFOs::*;
import AllocationTracker::*;
`include "DebugFlags.bsv"

`ifdef DEBUG_SCHEDULER
    `define DEBUG_SCHEDULER_DISPLAY(args) $display args
`else
    `define DEBUG_SCHEDULER_DISPLAY(args) if (False) $display args
`endif

interface Scheduler#(numeric type num_resources, numeric type num_slots, type config_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_allocated(StreamID sid);
    method Bool is_finished;
endinterface

module mkScheduler#(
    Vector#(num_resources, FIFOF#(Bool)) done_in,
    Vector#(num_resources, function Action configure(config_type s)) reconf_methods,
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic,
    FIFOF#(DataWithTarget) fabric_out,
    FIFOF#(GlobalPortID) invalidate_target,
    Vector#(num_resources, Tuple2#(XLoc, YLoc)) unit_coords,
    ComputeType my_compute_type
) (Scheduler#(num_resources, num_slots, config_type)) provisos
    (Add#(a__, TLog#(num_slots), 16),
     Add#(b__, TLog#(num_resources), 32),
     FShow#(config_type),
     Bits#(config_type, c__),
     Bits#(Maybe#(config_type), mb__),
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

    function DataWithTarget packRequest(RequestType rq, XLoc dx, YLoc dy);
        return DataWithTarget {
            x: dx, y: dy,
            data: pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq.location, ctr: rq.ctr },
                id: rq.request_id,
                ctr: 0
            })
        };
    endfunction

    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), Maybe#(config_type)) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(Location)) placements <- mkRegFileFull;

    Vector#(num_resources, Reg#(Bool)) resource_busy <- replicateM(mkReg(False));

    SchedulerReadyFIFOs#(num_resources) ready_fifos <- mkSchedulerReadyFIFOs;
    AllocationTracker#(num_resources, num_slots) alloc_tracker <- mkAllocationTracker;

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    FIFOF#(DataWithTarget) pending_flush_fifo <- mkSizedFIFOF(valueOf(NUM_PORTS));

    // State machine for flushing pending requests one port at a time after scheduling.
    // Stores (resource_idx, sid_slot, next_port_to_check).
    Reg#(Maybe#(Tuple3#(UInt#(TLog#(num_resources)), UInt#(TLog#(num_slots)), UInt#(TLog#(NUM_PORTS))))) flush_state <- mkReg(tagged Invalid);

    function Vector#(num_resources, Bool) allIdle();
        function Bool idleAt(Integer i);
            return !resource_busy[i];
        endfunction
        return genWith(idleAt);
    endfunction

    (* descending_urgency = "drain_done, schedule_it" *)
    rule drain_done if (started);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            if (done_in[i].notEmpty) begin
                let b = done_in[i].first;
                done_in[i].deq;
                if (b)
                    resource_busy[i] <= False;
            end
        end
    endrule

    rule drain_pending_flush if (pending_flush_fifo.notEmpty &&& fabric_out.notFull);
        fabric_out.enq(pending_flush_fifo.first);
        pending_flush_fifo.deq;
    endrule

    rule schedule_it if (started &&& !isValid(flush_state));
        let idle = allIdle();
        let all_heads = ready_fifos.allHeadMaybe();

        function UInt#(16) entryTs(SchedulerReadyEntry e) = tpl_2(e);

        function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) mkTaggedCandidate(Integer i) =
            (idle[i] && isValid(all_heads[i]))
                ? tagged Valid tuple2(fromInteger(i), validValue(all_heads[i]))
                : tagged Invalid;

        function Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) maxByTimestamp(
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) a,
            Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry)) b
        ) = !isValid(a) ? b :
            !isValid(b) ? a :
            (entryTs(tpl_2(validValue(a))) >= entryTs(tpl_2(validValue(b)))) ? a : b;

        Vector#(num_resources, Maybe#(Tuple2#(UInt#(TLog#(num_resources)), SchedulerReadyEntry))) tagged_candidates = genWith(mkTaggedCandidate);
        let best_candidate = fold(maxByTimestamp, tagged_candidates);

        Maybe#(UInt#(TLog#(num_resources))) chosen_ri = tagged Invalid;
        GlobalPortID next_node = ?;

        if (best_candidate matches tagged Valid .winner) begin
            chosen_ri = tagged Valid tpl_1(winner);
            SchedulerReadyEntry sre = tpl_2(winner);
            next_node = tpl_1(sre);
        end

        if (chosen_ri matches tagged Valid .idx) begin
            let allocated = alloc_tracker.lookup(next_node);

            if (allocated matches tagged Valid .v) begin
                `DEBUG_SCHEDULER_DISPLAY(("schedule_it: node already allocated ", fshow(next_node)));
            end else begin
                case (configs.sub(truncate(next_node.sid.id))) matches
                    tagged Valid .next_config: begin
                        ready_fifos.deq(idx);
                        marked_as_ready.upd(truncate(next_node.sid.id), False);

                        let old_mapping = alloc_tracker.getMapping(idx);
                        alloc_tracker.setMapping(idx, tagged Valid next_node);
                        alloc_tracker.updateStreamToResource(truncate(next_node.sid.id), tagged Valid idx);

                        `DEBUG_SCHEDULER_DISPLAY(("Next config: ", fshow(next_config)));
                        reconf_methods[idx](next_config);
                        resource_busy[idx] <= True;

                        if (old_mapping matches tagged Valid .g) begin
                            invalidate_target.enq(GlobalPortID { sid: g.sid, pid: 0 });
                        end

                        UInt#(TLog#(num_slots)) sid_slot = truncate(next_node.sid.id);
                        flush_state <= tagged Valid tuple3(idx, sid_slot, 0);
                    end
                    tagged Invalid: begin
                        `DEBUG_SCHEDULER_DISPLAY(("FATAL: schedule with Invalid config slot ", next_node.sid.id));
                    end
                endcase
            end
        end
    endrule

    rule flush_pending_requests if (flush_state matches tagged Valid .fs);
        let ri = tpl_1(fs);
        let slot = tpl_2(fs);
        let port = tpl_3(fs);
        let coords = idToGlobalCoords(ri);

        if (pending_request[port].sub(slot) matches tagged Valid .rq) begin
            `DEBUG_SCHEDULER_DISPLAY(("flush_pending: forwarding buffered request port ", port, " to (", tpl_1(coords), ",", tpl_2(coords), ")"));
            pending_flush_fifo.enq(packRequest(rq, tpl_1(coords), tpl_2(coords)));
            pending_request[port].upd(slot, tagged Invalid);
        end

        if (port == fromInteger(valueOf(NUM_PORTS) - 1))
            flush_state <= tagged Invalid;
        else
            flush_state <= tagged Valid tuple3(ri, slot, port + 1);
    endrule

    function Bool is_for_me(RequestChannel rq);
        case (rq) matches
            tagged Tag_Request .r: return r.request_id.sid.compute_type == my_compute_type;
            default: return False;
        endcase
    endfunction

    (* descending_urgency = "flush_pending_requests, schedule_it" *)
    (* descending_urgency = "drain_pending_flush, handle_request" *)
    (* descending_urgency = "drain_done, handle_request" *)
    (* descending_urgency = "handle_request, schedule_it" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& is_for_me(tpl_2(request_from_ic.first)));
        `DEBUG_SCHEDULER_DISPLAY(("handle_request ", fshow(request_from_ic.first)));
        let req_tup = request_from_ic.first;
        let rq = tpl_2(req_tup);

        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                let allocated = alloc_tracker.lookup4(id);
                let is_ready = marked_as_ready.sub(truncate(id.sid.id));
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);

                if (allocated matches tagged Valid .v) begin
                    if (fabric_out.notFull) begin
                        request_from_ic.deq;
                        let coords = idToGlobalCoords(v);
                        fabric_out.enq(packRequest(rq_type, tpl_1(coords), tpl_2(coords)));
                    end
                end else begin
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid rq_type);
                    if (!is_ready) begin
                        marked_as_ready.upd(truncate(id.sid.id), True);
                        let placement = placements.sub(truncate(id.sid.id));
                        let entry = tuple2(id, ready_counter);
                        ready_counter <= ready_counter + 1;
                        if (placement matches tagged Valid .loc) begin
                            let maybe_ri = locationToResourceIdx(loc);
                            if (maybe_ri matches tagged Valid .ri) begin
                                ready_fifos.enq(ri, entry);
                            end
                        end
                    end
                end
            end
            default: begin
                request_from_ic.deq;
            end
        endcase
    endrule

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        `DEBUG_SCHEDULER_DISPLAY(("write_config id ", id, " ", fshow(cfg)));
        configs.upd(id, tagged Valid cfg);
        marked_as_ready.upd(id, is_ready);
        let placement = getPlacement(cfg);
        placements.upd(id, placement);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            pending_request[i].upd(id, tagged Invalid);
        if (is_ready) begin
            let gpid = GlobalPortID { sid: getStreamID(cfg), pid: 0 };
            let entry = tuple2(gpid, ready_counter);
            ready_counter <= ready_counter + 1;
            if (placement matches tagged Valid .loc) begin
                let maybe_ri = locationToResourceIdx(loc);
                if (maybe_ri matches tagged Valid .ri &&& ready_fifos.allNotFull()) begin
                    ready_fifos.enq(ri, entry);
                end
            end
        end
    endmethod

    method Action start();
        started <= True;
    endmethod

    method Bool is_allocated(StreamID sid);
        return alloc_tracker.isAllocated(sid);
    endmethod

    method Bool is_finished();
        function Bool isFalse(Bool x) = !x;
        return started &&& all(isFalse, readVReg(resource_busy)) &&& !ready_fifos.anyNotEmpty();
    endmethod

endmodule
