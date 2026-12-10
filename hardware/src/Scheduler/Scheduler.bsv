import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import RegFile::*;
import BRAMCore::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import ConfigReg::*;
import DReg::*;
import Configs::*;
import HandshakeTypes::*;
// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_SCHEDULER 1

`define DEBUG_SCHEDULER_DISPLAY(args) (`DEBUG_SCHEDULER != 0 ? $display args : noAction)

typedef Tuple3#(GlobalPortID, UInt#(16), OrderIndex) SchedulerReadyEntry;

// Destination SID/port come from the dispatched context and bank index;
// target location is this scheduler's active location. Only requester state
// needs storage: 12 + 8 + 2 bits, plus the Maybe validity bit = 23 bits.
typedef struct {
    Location location;
    RequestCtrType ctr;
    PortID requester_port;
} PendingRequest deriving (Bits, Eq, FShow);


// A single-resource, embedded scheduler: one instance lives inside each
// reconfigurable group and schedules only that group's own physical
// resource (never a pool of many). Config application and request
// hand-off are direct method calls into the owning group -- there is no
// fabric round-trip, because the scheduler and the resource it schedules
// share the same module instance.
interface Scheduler#(numeric type num_slots, type config_type);
    method Action set_location(Location new_location);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_finished();
    method Action put_done();

    // Transactional configuration hand-off.  The dispatch state changes
    // performed by get() occur only when the owning group can accept and
    // apply the returned configuration in the same atomic rule.
    interface Get#(config_type) next_config;

    method Action put_request(RequestChannel rq);

    // A buffered request whose target SID is (now) mapped to this
    // resource, ready to be handed to the matching input port's own
    // handshake logic.
    method Maybe#(PortID) delivery_port();
    method ActionValue#(Tuple2#(PortID, RequestType)) get_delivery();
endinterface

module mkSchedulerCoreForPorts#(Location location, Vector#(num_ports, Bool) port_shape)(Scheduler#(num_slots, config_type)) provisos (
    Add#(a__, TLog#(num_slots), 16),
    FShow#(config_type),
    Bits#(config_type, c__),
    Bits#(Maybe#(config_type), mb__),
    Eq#(StreamID),
    HasStreamID#(config_type),
    HasPlacement#(config_type),
    HasOrderIndex#(config_type),
    Add#(1, e__, num_slots));

    // Optional one-time relocation; constructor coordinates remain the default.
    // A constant Invalid reset avoids using a runtime port as a register reset.
    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Maybe#(StreamID)) presently_mapped <- mkReg(tagged Invalid);
    Reg#(Bool) resource_busy <- mkReg(False);

    FIFOF#(RequestChannel) request_from_ic <- mkFIFOF;

    // Config writes are pre-start only; runtime reads use the same synchronous
    // RAM port. Keep validity separately so uninitialized RAM is never read.
    BRAM_PORT#(UInt#(TLog#(num_slots)), config_type) configs
        <- mkBRAMCore1(valueOf(num_slots), False);
    Vector#(num_slots, Reg#(Bool)) config_valid <- replicateM(mkReg(False));

    // Exactly one read may be outstanding. The ready head remains queued
    // until next_config.get commits, including while the owner is stalled.
    Reg#(Bool) config_read_pending <- mkReg(False);
    FIFOF#(config_type) fetched_config <- mkSizedFIFOF(1);
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFile(0, fromInteger(valueOf(num_slots) - 1));

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    // One pending ready entry per local configuration slot.
    FIFOF#(SchedulerReadyEntry) ready_fifo <- mkSizedFIFOF(valueOf(num_slots));

    Vector#(num_ports, RegFile#(UInt#(TLog#(num_slots)), Maybe#(PendingRequest))) pending_request
        <- replicateM(mkRegFile(0, fromInteger(valueOf(num_slots) - 1)));

    // Sized for the worst case: one flush burst (at most num_ports entries)
    // plus immediate-forward traffic from handle_request in flight at once.
    FIFOF#(Tuple2#(PortID, RequestType)) delivery_fifo <- mkSizedFIFOF(2 * valueOf(num_ports));

    // State machine for flushing pending requests one port at a time after
    // a slot is dispatched. Stores (sid_slot, next_port_to_check).
    Reg#(Maybe#(Tuple2#(UInt#(TLog#(num_slots)), PortID))) flush_state <- mkReg(tagged Invalid);

    // Per-slot order index (0 = unconstrained). Written at config time.
    RegFile#(UInt#(TLog#(num_slots)), OrderIndex) sid_order_index <- mkRegFileFull;

    // Highest order level scheduled so far on this resource.
    Reg#(OrderIndex) resource_order_level <- mkReg(0);

    // Ready entries waiting on an ordering constraint.
    Vector#(num_slots, Reg#(Maybe#(SchedulerReadyEntry))) order_waiting
        <- replicateM(mkReg(tagged Invalid));

    // State machine for promoting entries from order_waiting after the
    // order level advances. Stores the next scan index.
    Reg#(Maybe#(UInt#(TLog#(num_slots)))) promote_state <- mkReg(tagged Invalid);

    Reg#(UInt#(16)) order_waiting_count <- mkReg(0);

    function Bool is_free_slot(Maybe#(SchedulerReadyEntry) x) = !isValid(x);

    // Select from current occupancy in the allocating transaction. A cached
    // index can name an occupied slot on consecutive requests, overwriting
    // the earlier entry and permanently blocking ordered configurations.
    function Maybe#(UInt#(TLog#(num_slots))) free_order_slot();
        return findIndex(is_free_slot, readVReg(order_waiting));
    endfunction

    function Bool order_eligible(OrderIndex z) = (z == 0) || (z <= resource_order_level);

    function Bool head_is_allocated();
        Bool allocated = False;
        if (ready_fifo.notEmpty) begin
            GlobalPortID next_node = tpl_1(ready_fifo.first);
            allocated = presently_mapped matches tagged Valid .s ? s == next_node.sid : False;
        end
        return allocated;
    endfunction

    function Bool head_config_is_valid();
        Bool valid = False;
        if (ready_fifo.notEmpty) begin
            GlobalPortID next_node = tpl_1(ready_fifo.first);
            UInt#(TLog#(num_slots)) sid_slot = truncate(next_node.sid.id);
            valid = config_valid[sid_slot];
        end
        return valid;
    endfunction

    rule fetch_head_config if (started &&& !resource_busy &&& !isValid(flush_state)
                               &&& !isValid(promote_state) &&& ready_fifo.notEmpty
                               &&& order_eligible(tpl_3(ready_fifo.first))
                               &&& !head_is_allocated() &&& head_config_is_valid()
                               &&& !config_read_pending &&& !fetched_config.notEmpty);
        UInt#(TLog#(num_slots)) sid_slot = truncate(tpl_1(ready_fifo.first).sid.id);
        configs.put(False, sid_slot, ?);
        config_read_pending <= True;
    endrule

    rule capture_head_config if (config_read_pending);
        fetched_config.enq(configs.read);
        config_read_pending <= False;
    endrule

    // Stale duplicates do not represent a configuration transfer, so they
    // are discarded internally.  A real dispatch is performed only by the
    // transactional next_config.get() method below.
    rule drop_stale_ready if (started &&& !resource_busy &&& !isValid(flush_state)
                              &&& !isValid(promote_state) &&& ready_fifo.notEmpty
                              &&& order_eligible(tpl_3(ready_fifo.first))
                              &&& head_is_allocated()
                              &&& !config_read_pending &&& !fetched_config.notEmpty);
        SchedulerReadyEntry entry = ready_fifo.first;
        GlobalPortID next_node = tpl_1(entry);
        ready_fifo.deq;
        `DEBUG_SCHEDULER_DISPLAY(("drop_stale_ready: [SCHED_DROP_STALE] loc=(%0d,%0d) type=%0d sid=%0d port=%0d", active_location.x, active_location.y, pack(next_node.sid.compute_type), next_node.sid.id, next_node.pid));
    endrule

    rule flush_pending_requests if (flush_state matches tagged Valid .fs);
        let slot = tpl_1(fs);
        let port = tpl_2(fs);
        if (pending_request[port].sub(slot) matches tagged Valid .rq &&& delivery_fifo.notFull) begin
            RequestType request = RequestType {
                request_id: GlobalPortID { sid: fromMaybe(?, presently_mapped), pid: port },
                location: rq.location, ctr: rq.ctr, requester_port: rq.requester_port,
                target_location: active_location };
            delivery_fifo.enq(tuple2(port, request));
            pending_request[port].upd(slot, tagged Invalid);
        end
        if (!isValid(pending_request[port].sub(slot)) || delivery_fifo.notFull) begin
            if (port == fromInteger(valueOf(num_ports) - 1))
                flush_state <= tagged Invalid;
            else
                flush_state <= tagged Valid tuple2(slot, port + 1);
        end
    endrule

    rule promote_order_waiting if (promote_state matches tagged Valid .scan_idx &&& !isValid(flush_state));
        if (order_waiting[scan_idx] matches tagged Valid .sre) begin
            OrderIndex z = tpl_3(sre);
            if (order_eligible(z) && ready_fifo.notFull) begin
                ready_fifo.enq(sre);
                order_waiting[scan_idx] <= tagged Invalid;
                order_waiting_count <= order_waiting_count - 1;
                `DEBUG_SCHEDULER_DISPLAY(("promote_order_waiting: promoted SID ", tpl_1(sre).sid.id));
            end
        end
        if (scan_idx == fromInteger(valueOf(num_slots) - 1))
            promote_state <= tagged Invalid;
        else
            promote_state <= tagged Valid (scan_idx + 1);
    endrule

    (* descending_urgency = "promote_order_waiting, handle_request" *)
    rule handle_request if (started &&& request_from_ic.notEmpty);
        let rq = request_from_ic.first;
        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                Bool allocated = (presently_mapped matches tagged Valid .s ? s == id.sid : False);
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);
                let is_ready = marked_as_ready.sub(sid_slot);

                if (allocated) begin
                    if (delivery_fifo.notFull) begin
                        request_from_ic.deq;
                        delivery_fifo.enq(tuple2(id.pid, rq_type));
                    end
                end else begin
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid PendingRequest {
                        location: rq_type.location, ctr: rq_type.ctr,
                        requester_port: rq_type.requester_port });
                    if (!is_ready) begin
                        marked_as_ready.upd(sid_slot, True);
                        let z = sid_order_index.sub(sid_slot);
                        let entry = tuple3(id, ready_counter, z);
                        ready_counter <= ready_counter + 1;
                        if (order_eligible(z)) begin
                            if (ready_fifo.notFull)
                                ready_fifo.enq(entry);
                        end else begin
                            if (free_order_slot() matches tagged Valid .j) begin
                                order_waiting[j] <= tagged Valid entry;
                                order_waiting_count <= order_waiting_count + 1;
                                `DEBUG_SCHEDULER_DISPLAY(("handle_request: SID ", id.sid.id, " order-blocked, buffered in order_waiting[", j, "]"));
                            end else
                                `DEBUG_SCHEDULER_DISPLAY(("FATAL: order_waiting full"));
                        end
                    end
                end
            end
            default: request_from_ic.deq;
        endcase
    endrule

`ifndef SYNTHESIS
    Reg#(UInt#(32)) dbg_fin_ctr <- mkReg(0);
    rule dbg_not_finished if (started);
        dbg_fin_ctr <= dbg_fin_ctr + 1;
        Bool fin = !resource_busy && !ready_fifo.notEmpty
                   && order_waiting_count == 0 && !isValid(promote_state);
        if (!fin && pack(dbg_fin_ctr)[9:0] == 0)
            $display("SCHED_NOTFIN loc=(%0d,%0d) busy=%b readyNE=%b ow=%0d promote=%0d",
                     active_location.x, active_location.y,
                     resource_busy, ready_fifo.notEmpty, order_waiting_count,
                     isValid(promote_state) ? 1 : 0);
    endrule
`endif

    method Action set_location(Location new_location)
        if (!location_locked && !started && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
    endmethod

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        location_locked <= True;
        if (getPlacement(cfg) matches tagged Valid .loc &&& loc == active_location) begin
            UInt#(32) full_id = zeroExtend(getStreamID(cfg).id);
            if (full_id >= fromInteger(valueOf(num_slots))) begin
                $display("SCHEDULER_STREAM_ID_OUT_OF_RANGE loc=(%0d,%0d) sid=%0d capacity=%0d",
                    active_location.x, active_location.y, getStreamID(cfg).id, valueOf(num_slots));
                $finish(1);
            end else begin
            UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
            `DEBUG_SCHEDULER_DISPLAY(("write_config id %0d [SCHED_CONFIG] loc=(%0d,%0d) type=%0d sid=%0d slot=%0d order=%0d ready=%0d bits=%h", id, active_location.x, active_location.y, pack(getStreamID(cfg).compute_type), getStreamID(cfg).id, id, getOrderIndex(cfg), is_ready, pack(cfg)));
            configs.put(True, id, cfg);
            config_valid[id] <= True;
            marked_as_ready.upd(id, is_ready);
            let z = getOrderIndex(cfg);
            sid_order_index.upd(id, z);
            for (Integer i = 0; i < valueOf(num_ports); i = i + 1)
                pending_request[i].upd(id, tagged Invalid);
            if (is_ready) begin
                let gpid = GlobalPortID { sid: getStreamID(cfg), pid: 0 };
                let entry = tuple3(gpid, ready_counter, z);
                ready_counter <= ready_counter + 1;
                if (order_eligible(z)) begin
                    if (ready_fifo.notFull)
                        ready_fifo.enq(entry);
                end else begin
                    if (free_order_slot() matches tagged Valid .j) begin
                        order_waiting[j] <= tagged Valid entry;
                        order_waiting_count <= order_waiting_count + 1;
                    end
                end
            end
            end
        end
    endmethod

    method Action start();
        started <= True;
    endmethod

    method Bool is_finished();
        return started
            && !resource_busy
            && !ready_fifo.notEmpty
            && order_waiting_count == 0
            && !isValid(promote_state);
    endmethod

    method Action put_done();
        resource_busy <= False;
    endmethod

    interface Get next_config;
        method ActionValue#(config_type) get()
            if (started &&& !resource_busy &&& !isValid(flush_state)
                &&& !isValid(promote_state) &&& ready_fifo.notEmpty
                &&& order_eligible(tpl_3(ready_fifo.first))
                &&& !head_is_allocated() &&& fetched_config.notEmpty);
            SchedulerReadyEntry entry = ready_fifo.first;
            GlobalPortID next_node = tpl_1(entry);
            OrderIndex z = tpl_3(entry);
            UInt#(TLog#(num_slots)) sid_slot = truncate(next_node.sid.id);
            config_type cfg = fetched_config.first;
            fetched_config.deq;

            ready_fifo.deq;
            marked_as_ready.upd(sid_slot, False);
            presently_mapped <= tagged Valid next_node.sid;
            resource_busy <= True;
            flush_state <= tagged Valid tuple2(sid_slot, 0);
            // The highest representable order must not wrap back to zero:
            // other ready configurations may still share that final level.
            OrderIndex next_level = z == maxBound ? z : z + 1;
            if (next_level > resource_order_level) begin
                resource_order_level <= next_level;
                promote_state <= tagged Valid 0;
                `DEBUG_SCHEDULER_DISPLAY(("next_config.get: advancing order level to ", next_level));
            end
            return cfg;
        endmethod
    endinterface

    method Action put_request(RequestChannel rq);
        case (rq) matches
            tagged Tag_Request .request: begin
                UInt#(32) full_id = zeroExtend(request.request_id.sid.id);
                if (full_id >= fromInteger(valueOf(num_slots))) begin
                    $display("SCHEDULER_STREAM_ID_OUT_OF_RANGE request sid=%0d capacity=%0d", full_id, valueOf(num_slots));
                    $finish(1);
                end else request_from_ic.enq(rq);
            end
            default: request_from_ic.enq(rq);
        endcase
    endmethod

    method Maybe#(PortID) delivery_port();
        if (delivery_fifo.notEmpty)
            return tagged Valid tpl_1(delivery_fifo.first);
        else
            return tagged Invalid;
    endmethod

    method ActionValue#(Tuple2#(PortID, RequestType)) get_delivery();
        delivery_fifo.deq;
        return delivery_fifo.first;
    endmethod

endmodule

// Legacy groups retain exactly four pending-request banks and flush steps.
module mkSchedulerCore#(Location location)(Scheduler#(num_slots, config_type)) provisos (
    Add#(a__, TLog#(num_slots), 16), FShow#(config_type),
    Bits#(config_type,c__), Bits#(Maybe#(config_type),mb__), Eq#(StreamID),
    HasStreamID#(config_type), HasPlacement#(config_type),
    HasOrderIndex#(config_type), Add#(1,e__,num_slots));
    Vector#(NUM_PORTS,Bool) shape=replicate(False);
    let sc <- mkSchedulerCoreForPorts(location,shape);
    return sc;
endmodule
