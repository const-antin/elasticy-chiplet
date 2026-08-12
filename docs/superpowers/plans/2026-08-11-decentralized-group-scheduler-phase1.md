# Decentralized Group Scheduler Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the central, multi-resource schedulers (one instance per compute type inside `mkModernHeteroSystem`, each managing a pool of physical groups) with a single-resource scheduler embedded inside each reconfigurable group itself, wire every group around it end-to-end (config application, request interception/hand-off, done routing), address requests directly to their target instead of a shared scheduler corner, and remove the resulting dead central-scheduling logic from `ModernHeteroSystem`/`MultiChipSystem`. By the end, `mkModernHeteroSystem` contains no scheduling logic — only unit instantiation, fabric wiring, and fan-out/fan-in plumbing.

**Architecture:** `Scheduler#(num_slots, config_type)` (in `src/Scheduler/Scheduler.bsv`) drops its `num_resources` type parameter and its fabric-facing methods (`to_fabric`, the `dones` vector, coordinate mapping). It always schedules exactly the one resource co-located with it: `write_config` self-filters by comparing the instruction's placement to the scheduler's own `Location` argument (so callers can broadcast without routing logic), config is handed to the embedding module as a same-cycle wide-vector pulse instead of network fragments, and a buffered `Tag_Request` is handed back to the embedding module (tagged with which port it's for) instead of being re-injected into the fabric. Each group's per-port fabric-ingress rule inspects every incoming message: `Tag_Request`/`Tag_Terminate` go to the embedded scheduler (which rides the ordinary data lane already, per `VCInterconnect.bsv`'s `vc_data_is_privileged` — no new fabric port needed), everything else passes through to that port's handshake as before. `HandshakeFabricBridge` is updated so those requests are addressed directly to the target's own location instead of a shared scheduler corner. This same shape is applied to all four group types, then the now-dead central-scheduler plumbing is removed from `ModernHeteroSystem`/`MultiChipSystem`.

**Tech Stack:** Bluespec SystemVerilog (BSV), built/simulated via `bsc`/Bluesim through this repo's `make TOPFILE=... TOPMODULE=... b_all` pattern (see `res/Include_Makefile.mk`; no named Makefile target is required — `TOPFILE`/`TOPMODULE` can be passed ad hoc).

## Global Constraints

- **Task order matters and is not arbitrary.** Tasks 1-6 are independently testable in order (each depends only on the previous). Task 7 (removing `ModernHeteroSystem`/`MultiChipSystem`'s central-scheduler plumbing) must not start until Tasks 2-6 are done — every group must already schedule itself and accept directly-addressed requests before it's safe to delete the old dispatch path, or the system would compile but never schedule anything. Task 8 (deleting obsolete tests) can happen any time after Task 1 (it doesn't depend on the others) but is listed last.
- Until Task 7 lands, `src/System/ModernHeteroSystem.bsv`, `src/System/MultiChipSystem.bsv`, and several files under `test/Scheduler/` and `test/System/` reference the **old** multi-resource `Scheduler#(num_resources, num_slots, config_type)` interface and old module signatures directly, and will fail to compile. This is expected and acceptable: nothing in Tasks 1-6's build/test commands transitively imports any of those files, so they don't block verifying that work. Don't try to fix them before Task 7.
- "Test" in each task means: compile with `bsc` via `make TOPFILE=... TOPMODULE=... b_all` and confirm the Bluesim run prints the success path (`test_success()`/`=== ALL TESTS PASSED ===` → the harness's pass output) rather than hanging or calling `test_failure*()`/`$finish(1)`. BSV/hardware development is iterative against the compiler (type errors, rule-conflict errors, scheduling errors) — expect to cycle on `bsc` diagnostics; that iteration is itself "running the test," not a plan failure.
- Keep `MAX_STREAM_IDS_PER_TYPE` (`src/Parameters.bsv`, currently `15`) and `NUM_IO`/`NUM_CU`/`NUM_PMU` (`src/System/ModernHeteroSystemImports.bsv`, currently `1`) as they are — they're part of the same in-flight downsizing the user already did and are unrelated to this change.
- `Reconfigurable_META_CHAIN_3.bsv` is out of scope everywhere in this plan (see "Deliberately not in this plan" at the end) — don't touch it even though it shares the old fragment-interception shape with the four groups this plan does migrate.

## File Structure

- `src/Scheduler/Scheduler.bsv` — rewritten: `Scheduler#(num_slots, config_type)` interface (single resource, no fabric methods) + `mkSchedulerCore#(Location location)`.
- `src/Scheduler/SchedulerImport.bsv` — rewritten: thin `(* synthesize *)` wrappers (`mkIOScheduler`, `mkCUScheduler`, `mkMMUScheduler`, `mkPMUScheduler`) over `mkSchedulerCore`, each just fixing `config_type`. Dead coordinate-vector helpers removed.
- `src/System/ModernHeteroSystemImports.bsv` — dead `*_id_to_coords`/`*_coords_to_id` helper functions removed (only consumer was the old `mkSchedulerCore`).
- `src/SCU/Groups/Reconfigurable_IO_3META.bsv` — finished: embedded scheduler wired for config application, per-port request/data demux feeding the scheduler, `write_config`/`start`/`is_finished` passthrough; dead fragment-reassembly code removed.
- `src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv`, `Reconfigurable_MATMUL_0PRE_0POST.bsv`, `Reconfigurable_PMU_3META_COMPUTE.bsv` — same treatment as `Reconfigurable_IO_3META.bsv` (Tasks 3-5).
- `src/Handshake/HandshakeFabricBridge.bsv` — Leg A addresses `Tag_Request`/`Tag_Terminate` directly to the target's location instead of a shared scheduler corner (Task 6).
- `src/System/ModernHeteroSystem.bsv`, `src/System/MultiChipSystem.bsv` — central scheduler instantiation/routing/fabric-injection removed; replaced by broadcasting `write_config`/`start` to every unit and aggregating `is_finished` (Task 7).
- `test/Scheduler/SchedulerTest.bsv` — two smoke tests: `mkSchedulerSmokeTest` (Task 1, exercises `mkIOScheduler` directly) and `mkGroupSchedulerSmokeTest` (Task 2, exercises the full `mkReconfigurableIO_3META`).

---

## Task 1: Single-resource embedded `Scheduler` core

**Files:**
- Modify: `src/Scheduler/Scheduler.bsv` (full rewrite)
- Modify: `src/Scheduler/SchedulerImport.bsv` (full rewrite)
- Modify: `src/System/ModernHeteroSystemImports.bsv:68-94` (delete 8 dead functions)
- Test: `test/Scheduler/SchedulerTest.bsv` (`mkSchedulerSmokeTest`)

**Interfaces:**
- Produces: `interface Scheduler#(numeric type num_slots, type config_type)` with methods `write_config(config_type, Bool)`, `start()`, `is_finished()`, `put_done()`, `config_ready()`, `get_next_config() : config_type`, `put_request(RequestChannel)`, `delivery_port() : Maybe#(PortID)`, `get_delivery() : ActionValue#(Tuple2#(PortID, RequestType))`.
- Produces: `module mkIOScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config))` — this is what Task 2 consumes.

- [ ] **Step 1: Write the new `Scheduler.bsv`**

Replace the entire contents of `src/Scheduler/Scheduler.bsv` with:

```bsv
import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import RegFile::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import DReg::*;
import Configs::*;
import HandshakeTypes::*;
`include "DebugFlags.bsv"

`ifdef DEBUG_SCHEDULER
    `define DEBUG_SCHEDULER_DISPLAY(args) $display args
`else
    `define DEBUG_SCHEDULER_DISPLAY(args) if (False) $display args
`endif

typedef Tuple3#(GlobalPortID, UInt#(16), OrderIndex) SchedulerReadyEntry;

typedef 8 MAX_ORDER_WAITING;

// A single-resource, embedded scheduler: one instance lives inside each
// reconfigurable group and schedules only that group's own physical
// resource (never a pool of many). Config application and request
// hand-off are direct method calls into the owning group -- there is no
// fabric round-trip, because the scheduler and the resource it schedules
// share the same module instance.
interface Scheduler#(numeric type num_slots, type config_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_finished();
    method Action put_done();

    // Pulses for exactly one cycle with the config to apply, the cycle a
    // slot is dispatched onto this resource.
    method Bool config_ready();
    method config_type get_next_config();

    method Action put_request(RequestChannel rq);

    // A buffered request whose target SID is (now) mapped to this
    // resource, ready to be handed to the matching input port's own
    // handshake logic.
    method Maybe#(PortID) delivery_port();
    method ActionValue#(Tuple2#(PortID, RequestType)) get_delivery();
endinterface

module mkSchedulerCore#(Location location)(Scheduler#(num_slots, config_type)) provisos (
    Add#(a__, TLog#(num_slots), 16),
    FShow#(config_type),
    Bits#(config_type, c__),
    Bits#(Maybe#(config_type), mb__),
    Eq#(StreamID),
    HasStreamID#(config_type),
    HasPlacement#(config_type),
    HasOrderIndex#(config_type),
    Add#(1, e__, num_slots));

    Reg#(Bool) started <- mkReg(False);
    Reg#(Maybe#(StreamID)) presently_mapped <- mkReg(tagged Invalid);
    Reg#(Bool) resource_busy <- mkReg(False);

    FIFOF#(RequestChannel) request_from_ic <- mkFIFOF;

    RegFile#(UInt#(TLog#(num_slots)), Maybe#(config_type)) configs <- mkRegFileFull;
    RegFile#(UInt#(TLog#(num_slots)), Bool) marked_as_ready <- mkRegFileFull;

    Reg#(UInt#(16)) ready_counter <- mkReg(0);

    FIFOF#(SchedulerReadyEntry) ready_fifo <- mkSizedFIFOF(valueOf(5));

    Vector#(NUM_PORTS, RegFile#(UInt#(TLog#(num_slots)), Maybe#(RequestType))) pending_request
        <- replicateM(mkRegFileFull);

    // Sized for the worst case: one flush burst (at most NUM_PORTS entries)
    // plus immediate-forward traffic from handle_request in flight at once.
    FIFOF#(Tuple2#(PortID, RequestType)) delivery_fifo <- mkSizedFIFOF(2 * valueOf(NUM_PORTS));

    // State machine for flushing pending requests one port at a time after
    // a slot is dispatched. Stores (sid_slot, next_port_to_check).
    Reg#(Maybe#(Tuple2#(UInt#(TLog#(num_slots)), PortID))) flush_state <- mkReg(tagged Invalid);

    // Per-slot order index (0 = unconstrained). Written at config time.
    RegFile#(UInt#(TLog#(num_slots)), OrderIndex) sid_order_index <- mkRegFileFull;

    // Highest order level scheduled so far on this resource.
    Reg#(OrderIndex) resource_order_level <- mkReg(0);

    // Ready entries waiting on an ordering constraint.
    Vector#(MAX_ORDER_WAITING, Reg#(Maybe#(SchedulerReadyEntry))) order_waiting
        <- replicateM(mkReg(tagged Invalid));

    // State machine for promoting entries from order_waiting after the
    // order level advances. Stores the next scan index.
    Reg#(Maybe#(UInt#(TLog#(MAX_ORDER_WAITING)))) promote_state <- mkReg(tagged Invalid);

    Reg#(UInt#(16)) order_waiting_count <- mkReg(0);

    Reg#(Maybe#(UInt#(TLog#(MAX_ORDER_WAITING)))) free_order_slot <- mkReg(tagged Invalid);

    Wire#(config_type) w_next_config <- mkWire;
    PulseWire config_ready_pulse <- mkPulseWire;

    function Bool is_free_slot(Maybe#(SchedulerReadyEntry) x) = !isValid(x);

    rule compute_free_order_slot;
        free_order_slot <= findIndex(is_free_slot, readVReg(order_waiting));
    endrule

    function Bool order_eligible(OrderIndex z) = (z == 0) || (z <= resource_order_level);

    (* descending_urgency = "flush_pending_requests, schedule_execute" *)
    rule schedule_execute if (started &&& !resource_busy &&& !isValid(flush_state)
                               &&& !isValid(promote_state) &&& ready_fifo.notEmpty
                               &&& order_eligible(tpl_3(ready_fifo.first)));
        SchedulerReadyEntry entry = ready_fifo.first;
        GlobalPortID next_node = tpl_1(entry);
        OrderIndex z = tpl_3(entry);
        Bool allocated = (presently_mapped matches tagged Valid .s &&& s == next_node.sid) ? True : False;
        if (allocated) begin
            // Stale duplicate: this SID already ran (or is running) on this
            // resource. Drop it so is_finished (ready_fifo empty) can assert.
            ready_fifo.deq;
            `DEBUG_SCHEDULER_DISPLAY(("schedule_execute: node already allocated, dropping stale ready entry ", fshow(next_node)));
        end else begin
            UInt#(TLog#(num_slots)) sid_slot = truncate(next_node.sid.id);
            case (configs.sub(sid_slot)) matches
                tagged Valid .next_config: begin
                    ready_fifo.deq;
                    marked_as_ready.upd(sid_slot, False);
                    presently_mapped <= tagged Valid next_node.sid;
                    w_next_config <= next_config;
                    config_ready_pulse.send();
                    resource_busy <= True;
                    flush_state <= tagged Valid tuple2(sid_slot, 0);
                    if (z >= resource_order_level) begin
                        resource_order_level <= z + 1;
                        promote_state <= tagged Valid 0;
                        `DEBUG_SCHEDULER_DISPLAY(("schedule_execute: advancing order level to ", z + 1));
                    end
                end
                tagged Invalid: begin
                    `DEBUG_SCHEDULER_DISPLAY(("FATAL: schedule with Invalid config slot ", sid_slot));
                end
            endcase
        end
    endrule

    rule flush_pending_requests if (flush_state matches tagged Valid .fs);
        let slot = tpl_1(fs);
        let port = tpl_2(fs);
        if (pending_request[port].sub(slot) matches tagged Valid .rq &&& delivery_fifo.notFull) begin
            delivery_fifo.enq(tuple2(port, rq));
            pending_request[port].upd(slot, tagged Invalid);
        end
        if (port == fromInteger(valueOf(NUM_PORTS) - 1))
            flush_state <= tagged Invalid;
        else
            flush_state <= tagged Valid tuple2(slot, port + 1);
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
        if (scan_idx == fromInteger(valueOf(MAX_ORDER_WAITING) - 1))
            promote_state <= tagged Invalid;
        else
            promote_state <= tagged Valid (scan_idx + 1);
    endrule

    (* descending_urgency = "handle_request, schedule_execute" *)
    (* descending_urgency = "promote_order_waiting, handle_request" *)
    (* descending_urgency = "handle_request, compute_free_order_slot" *)
    rule handle_request if (started &&& request_from_ic.notEmpty);
        let rq = request_from_ic.first;
        case (rq) matches
            tagged Tag_Request .rq_type: begin
                let id = rq_type.request_id;
                Bool allocated = (presently_mapped matches tagged Valid .s &&& s == id.sid) ? True : False;
                UInt#(TLog#(num_slots)) sid_slot = truncate(id.sid.id);
                let is_ready = marked_as_ready.sub(sid_slot);

                if (allocated) begin
                    if (delivery_fifo.notFull) begin
                        request_from_ic.deq;
                        delivery_fifo.enq(tuple2(id.pid, rq_type));
                    end
                end else begin
                    request_from_ic.deq;
                    pending_request[id.pid].upd(sid_slot, tagged Valid rq_type);
                    if (!is_ready) begin
                        marked_as_ready.upd(sid_slot, True);
                        let z = sid_order_index.sub(sid_slot);
                        let entry = tuple3(id, ready_counter, z);
                        ready_counter <= ready_counter + 1;
                        if (order_eligible(z)) begin
                            if (ready_fifo.notFull)
                                ready_fifo.enq(entry);
                        end else begin
                            if (free_order_slot matches tagged Valid .j) begin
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
                     location.x, location.y,
                     resource_busy, ready_fifo.notEmpty, order_waiting_count,
                     isValid(promote_state) ? 1 : 0);
    endrule
`endif

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        if (getPlacement(cfg) matches tagged Valid .loc &&& loc == location) begin
            UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
            `DEBUG_SCHEDULER_DISPLAY(("write_config id ", id, " ", fshow(cfg)));
            configs.upd(id, tagged Valid cfg);
            marked_as_ready.upd(id, is_ready);
            let z = getOrderIndex(cfg);
            sid_order_index.upd(id, z);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                pending_request[i].upd(id, tagged Invalid);
            if (is_ready) begin
                let gpid = GlobalPortID { sid: getStreamID(cfg), pid: 0 };
                let entry = tuple3(gpid, ready_counter, z);
                ready_counter <= ready_counter + 1;
                if (order_eligible(z)) begin
                    if (ready_fifo.notFull)
                        ready_fifo.enq(entry);
                end else begin
                    if (free_order_slot matches tagged Valid .j) begin
                        order_waiting[j] <= tagged Valid entry;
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
        return started
            && !resource_busy
            && !ready_fifo.notEmpty
            && order_waiting_count == 0
            && !isValid(promote_state);
    endmethod

    method Action put_done();
        resource_busy <= False;
    endmethod

    method Bool config_ready();
        return config_ready_pulse;
    endmethod

    method config_type get_next_config();
        return w_next_config;
    endmethod

    method Action put_request(RequestChannel rq);
        request_from_ic.enq(rq);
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
```

Notable deletions vs. the old file (all dead once there's exactly one resource per scheduler and no fabric round-trip): the `Done`/`dones` vector interface, `to_fabric`/`packRequest`/`splitConfigToFrags`/the multi-fragment burst state (`sched_frag_*`), `x_off`/`y_off` + `unit_coords`/`coord_to_idx` + `idToGlobalCoords`/`locationToResourceIdx`, `my_compute_type`/`is_for_me` (every request that reaches `put_request` is already this group's by construction), and the `choose_ready_winner`/`schedule_execute` two-rule wire-pipelined split (needed before only to make an N-way `fold`/`genWith` max-by-timestamp selection cheap to schedule; with exactly one resource there's nothing to select among, so it collapses into one rule).

- [ ] **Step 2: Write the new `SchedulerImport.bsv`**

Replace the entire contents of `src/Scheduler/SchedulerImport.bsv` with:

```bsv
package SchedulerImport;

import Types::*;
import Parameters::*;
import Scheduler::*;
import Reconfigurable_Any::*;

(* synthesize *)
module mkIOScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkCUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkMMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkPMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

endpackage
```

`mkCUScheduler`/`mkMMUScheduler`/`mkPMUScheduler` aren't consumed by anything yet (their groups aren't migrated until Tasks 3-5) but cost nothing to update mechanically alongside `mkIOScheduler`, and keep the package self-consistent (it must compile as a whole).

- [ ] **Step 3: Delete the dead coordinate-mapping functions in `ModernHeteroSystemImports.bsv`**

In `src/System/ModernHeteroSystemImports.bsv`, delete the block (currently lines 68-94):

```bsv
// id → coords
function Tuple2#(XLoc, YLoc) io_id_to_coords(UInt#(TLog#(NUM_IO)) i)  =  tuple2(0, 0);
function Tuple2#(XLoc, YLoc) cu_id_to_coords(UInt#(TLog#(NUM_CU)) i)  =  tuple2(0, 0);
function Tuple2#(XLoc, YLoc) mmu_id_to_coords(UInt#(TLog#(NUM_MMU)) i) = tuple2(0, 0);
function Tuple2#(XLoc, YLoc) pmu_id_to_coords(UInt#(TLog#(NUM_PMU)) i) = tuple2(0, 0);

// coords → id (inverses of the _x/_y functions; arguments are raw grid coordinates)
function UInt#(TLog#(NUM_IO)) io_coords_to_id(Location l);
    let x = l.x;
    let y = l.y;
    if (y == 0)      return truncate((x - 1) / 2);
    else if (x == 0) return truncate(fromInteger(n) + (y - 1) / 2);
    else             return truncate(2*fromInteger(n) + (x - 1) / 2);
endfunction
function UInt#(TLog#(NUM_CU)) cu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 2) / 2) * fromInteger(n) + (x - 2) / 2); endfunction
function UInt#(TLog#(NUM_MMU)) mmu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 1) / 2) * fromInteger(n) + (x - 1) / 2); endfunction
function UInt#(TLog#(NUM_PMU)) pmu_coords_to_id(Location l);
    Bit#(32) xb = extend(pack(l.x));
    Bit#(32) yb = extend(pack(l.y));
    UInt#(32) xv = unpack(xb);
    UInt#(32) yv = unpack(yb);
    UInt#(32) q = yv - 1;
    UInt#(32) r;
    if (pack(q)[0] == 0) r = (xv - 2) / 2;
    else r = (xv - 1) / 2;
    return truncate(q * fromInteger(n) + r);
endfunction
```

These were only ever passed as the `unit_coords`/`coord_to_idx` callbacks to the old `mkSchedulerCore`; confirmed via `grep -rn` that nothing else in `src/` or `test/` references them. Leave `io_x`/`io_y`/`mmu_x`/`mmu_y`/`cu_x`/`cu_y`/`pmu_gx`/`pmu_gy`/`to_xloc`/`to_yloc` alone — `ModernHeteroSystem.bsv` uses those directly for unit placement, unrelated to the scheduler.

- [ ] **Step 4: Write the smoke test**

Replace the entire contents of `test/Scheduler/SchedulerTest.bsv` with:

```bsv
import Types::*;
import Parameters::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
import Scheduler::*;
import SchedulerImport::*;

module mkSchedulerSmokeTest (Test);
    Location loc          = Location { x: 3, y: 5 };
    Location other_loc     = Location { x: 1, y: 1 };
    Location requester_loc = Location { x: 0, y: 0 };

    Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched <- mkIOScheduler(loc);

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_IO };
    ReconfigurableIO_3META_Config cfg_mine = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: sid0, ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };

    // Same compute type, different physical location: write_config must
    // reject this outright so it never gets scheduled by `sched`.
    StreamID sid_other = StreamID { id: 1, compute_type: ComputeType_IO };
    ReconfigurableIO_3META_Config cfg_not_mine = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: sid_other, ready: True, targets: replicate(tagged Invalid),
        placement: tagged Valid other_loc, order_index: 0 };

    RequestType rq0 = RequestType {
        request_id: GlobalPortID { sid: sid0, pid: 2 },
        location: requester_loc, ctr: 0, requester_port: 3, target_location: loc };

    Reg#(Bool) saw_config_ready <- mkReg(False);

    rule watch_config;
        if (sched.config_ready()) begin
            saw_config_ready <= True;
            if (sched.get_next_config() != cfg_mine)
                test_failure_with_code(1); // placement gate let the wrong config through
        end
    endrule

    mkAutoFSM(seq
        action
            sched.write_config(cfg_not_mine, True);
            sched.write_config(cfg_mine, False);
        endaction
        sched.start();
        sched.put_request(tagged Tag_Request rq0);
        await(saw_config_ready);
        await(sched.delivery_port() matches tagged Valid .p &&& p == 2);
        action
            let d <- sched.get_delivery();
            if (tpl_1(d) != 2 || tpl_2(d).request_id != rq0.request_id)
                test_failure_with_code(2); // wrong port or wrong request handed back
        endaction
        sched.put_done();
        await(sched.is_finished);
        test_success();
    endseq);
endmodule
```

- [ ] **Step 5: Build and run**

```
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkSchedulerSmokeTest b_all
```

Iterate on `bsc` diagnostics until it compiles (expect at minimum: proviso/type mismatches to shake out on the first pass — check the exact error against the provisos list in Step 1 before changing logic). Once it compiles, confirm Bluesim runs to completion without hitting `test_failure_with_code`.

Expected: `test_success()` fires. If `await(saw_config_ready)` hangs, first check that `cfg_not_mine`'s placement mismatch is really being rejected (the whole point of the assertion in `watch_config`) rather than the request never reaching `handle_request`.

- [ ] **Step 6: Commit**

```bash
git add src/Scheduler/Scheduler.bsv src/Scheduler/SchedulerImport.bsv src/System/ModernHeteroSystemImports.bsv test/Scheduler/SchedulerTest.bsv
git commit -m "feat(Scheduler): collapse to a single-resource, embeddable scheduler core"
```

---

## Task 2: Finish `Reconfigurable_IO_3META`

**Files:**
- Modify: `src/SCU/Groups/Reconfigurable_IO_3META.bsv` (full rewrite)
- Test: `test/Scheduler/SchedulerTest.bsv` (add `mkGroupSchedulerSmokeTest`)

**Interfaces:**
- Consumes: `Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config)` from Task 1 (`write_config`, `start`, `is_finished`, `put_done`, `config_ready`, `get_next_config`, `put_request`, `delivery_port`, `get_delivery`).
- Produces: `ReconfigurableIO_3META` interface gains `write_config(ReconfigurableIO_3META_Config, Bool)`, `start()`, `is_finished() : Bool`. Loses `interface done` (already removed by the prior WIP edit).

- [x] **Step 1: Write the finished `Reconfigurable_IO_3META.bsv`**

> **SUPERSEDED — read this before the code block below.** The code that follows is what this task *started from*; it does not match what actually got committed. While executing this task, `bsc` revealed two genuine concurrency bugs in the single dynamically-indexed delivery-consumption rule shown below (an all-ports-not-full firing condition, and unconditional cross-port blocking), only visible via compiled `.sched` inspection — both fixed across two review rounds. The real, final, debugged mechanism (`pending_delivery`/`detect_delivery`/`consume_delivery`/`consume_delivery_1/2/3` + per-rule `descending_urgency` pragmas) lives in the actual committed `src/SCU/Groups/Reconfigurable_IO_3META.bsv` — read that file directly for the authoritative version of this task's output. Tasks 3-5 were dispatched against that real file, not against the code below; see the "Known limitations, accepted for now" section for what's still open even in the final version. This block is kept as a historical record of what was originally planned, not as a spec to re-implement from.

Replace the entire contents of `src/SCU/Groups/Reconfigurable_IO_3META.bsv` with:

```bsv
import Types::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableIOUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import Scheduler::*;
import SchedulerImport::*;
// State typedef moved to Reconfigurable_Any.bsv

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_IO_3META
`define DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(args) if (False) $display args
`endif

typedef 4 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

interface ReconfigurableIO_3META;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;

    method Action write_config(ReconfigurableIO_3META_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    (* always_ready *)
    method Bool reconfig_applied();
endinterface

(* synthesize *)
module mkReconfigurableIO_3META#(Location location)(ReconfigurableIO_3META);

    let scheduler <- mkIOScheduler(location);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    /****** Internal Pipeline ******/
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    /****** IO Interfaces ******/
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // Requests merged in from the fabric ingress plus this group's own
    // scheduler-flushed requests, feeding each port's handshake.
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[4];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    /****** Configuration State ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    /****** Internal Units ******/
    let io1 <- mkReconfigurableIOUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    rule drive_io1_credit_grants;
        io1.offchip_read_credit_grant(oc_rd_grant_w);
        io1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    // Snapshot io1's credit-wanted signals into ConfigRegs each cycle.
    // The value methods below read ONLY these regs, making them CF with
    // reconfigure_me (which writes io1 state through set_new_config).
    // Without this, BSC sees the value methods' read-set overlapping
    // reconfigure_me's write-set and marks them conflicting — any rule
    // that calls the value method then permanently blocks reconfigure_me.
    Reg#(Bool) rg_oc_rd_want[2] <- mkCReg(2, False);
    Reg#(Bool) rg_oc_wr_want[2] <- mkCReg(2, False);

    rule snapshot_credit_wants;
        rg_oc_rd_want[1] <= io1.offchip_read_credit_wanted();
        rg_oc_wr_want[1] <= io1.offchip_write_credit_wanted();
    endrule

    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
`ifndef SYNTHESIS
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG IO loc=(%0d,%0d) io1=%0d mu1=%0d mu2=%0d mu3=%0d",
                location.x, location.y,
                io1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued());
`endif
    endrule

    rule detect_done if (configured && !done_sent
        && io1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued());
        scheduler.put_done();
        done_sent <= True;
    endrule

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod 
            
            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    // This group's embedded scheduler applies configuration directly as a
    // wide vector -- no network fragmentation/reassembly, since the
    // scheduler and this pipeline share the same module instance.
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (scheduler.config_ready());
        let cfg = scheduler.get_next_config();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        io1.set_new_config(cfg.io1, new_id.sid);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        rg_oc_rd_want[0] <= False;
        rg_oc_wr_want[0] <= False;
        reconfig_applied_pulse.send();
    endrule

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    // Per port, in priority order:
    //  1. a request the scheduler has decided is ready to deliver (resource
    //     now configured for its SID) -- hand it to this port's handshake.
    //  2. a Tag_Request/Tag_Terminate arriving from the fabric on this same
    //     port -- feed it to the embedded scheduler instead of the
    //     handshake (it decides when to (re)configure and, later, produces
    //     case 1 once this resource is configured for the right SID).
    //  3. plain data -- pass through to this port's handshake untouched.
    // Tag_Request/Tag_Terminate ride the ordinary per-port fabric ingress
    // (same as data): they are not a "privileged" VC in the interconnect
    // (see vc_data_is_privileged in VCInterconnect.bsv), and HandshakeFabricBridge
    // addresses them directly to this group's own location -- see Task 6.
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule merge_port_input;
            if (scheduler.delivery_port() matches tagged Valid .p &&& p == fromInteger(i)
                    &&& handshake_input_fifos[i].notFull) begin
                let d <- scheduler.get_delivery();
                RequestType rq = tpl_2(d);
                ChannelMessage cm = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {
                        location: rq.location, ctr: rq.ctr,
                        requester_port: rq.requester_port, target_location: rq.target_location },
                    id: rq.request_id };
                handshake_input_fifos[i].enq(pack(cm));
            end else if (frominterconnect_fifof[i].fifof.notEmpty
                    &&& is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                frominterconnect_fifof[i].fifof.deq;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler.put_request(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler.put_request(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
            end else if (frominterconnect_fifof[i].fifof.notEmpty &&& handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), tpl_3(d), tpl_4(d)), id: cm.id });
                    end
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end 
            end
        end
    endrule
    
    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin 
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end
            end 
        end
    endrule 

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    // Also drain output FIFOs for ports whose target is Invalid (no downstream consumer).
    // Also drain stale messages that attach_out cannot process (wrong SID, wrong
    // message type, wrong pipeline stage) to prevent permanent pipeline blockage.
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Inner .data:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    method Action write_config(ReconfigurableIO_3META_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    method Bool offchip_read_credit_wanted();
        return rg_oc_rd_want[1];
    endmethod
    method Bool offchip_write_credit_wanted();
        return rg_oc_wr_want[1];
    endmethod
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
endmodule
```

Key deletions vs. the WIP file: `is_configuration`, `intercept_config_port0` (fragment reassembly), `forward_port_0`, `filtered_port0_fifo`, the reassembly regs (`reasm_vec`, `frags_received`, `frags_expected`), and the stale `done_fifo` declaration (its `interface done` was already removed by the prior edit, but the backing `FIFOF#(Bool) done_fifo <- mkFIFOF;` and the dead commented-out `disp_configuration_fifo_first` rule were left behind). Port 0 now flows through the same `merge_port_input`/`mkHandshakeTest` path as every other port — no more special case.

Note there is no new fabric-level port here at all: `Tag_Request`/`Tag_Terminate` already ride the ordinary per-port data lane end to end (confirmed by reading `VCInterconnect.bsv`'s `vc_data_is_privileged`, which marks only `Tag_Response` as needing the dedicated privileged egress lane), so once Task 6 changes where they're addressed, they simply arrive at `frominterconnect_fifof[i]` like any other message and `merge_port_input` demuxes them inline. An earlier version of this plan added a separate `scheduler_request_recv` port for this; that turned out to be unnecessary once the interconnect's routing was understood, so it's gone.

- [ ] **Step 2: Add the integration smoke test**

Append to `test/Scheduler/SchedulerTest.bsv` (same file as Task 1; add these imports to the top alongside the existing ones, then the new module at the bottom):

```bsv
import Reconfigurable_IO_3META::*;
```

```bsv
module mkGroupSchedulerSmokeTest (Test);
    Location loc = Location { x: 2, y: 2 };
    ReconfigurableIO_3META grp <- mkReconfigurableIO_3META(loc);

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_IO };
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: sid0, ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };

    RequestType rq0 = RequestType {
        request_id: GlobalPortID { sid: sid0, pid: 0 },
        location: Location { x: 0, y: 0 }, ctr: 0, requester_port: 1,
        target_location: loc };

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        // Drive port 0's ordinary fabric ingress directly -- Tag_Request rides
        // the same lane as data (see Task 6), so this is exactly what
        // HandshakeFabricBridge's Leg A will do once it addresses requests to
        // the target's own location instead of a scheduler corner.
        while (!saw_reconfig) action
            grp.recvs[0].datain(pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq0.location, ctr: rq0.ctr,
                    requester_port: rq0.requester_port, target_location: rq0.target_location },
                id: rq0.request_id }));
        endaction
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            if (!(resp matches tagged Tag_Response .r &&& r.request.request_id == rq0.request_id))
                test_failure_with_code(3);
        endaction
        test_success();
    endseq);
endmodule
```

Note the `while (!saw_reconfig) action ... endaction` retry loop driving `grp.recvs[0].datain(...)`: `RecvCommit.datain` (via `mkRecvCommitToFIFOF`'s internal `mkUnsafeDWire`) only holds its value for the single cycle it's driven, so a bare one-shot `datain(...)` step could in principle race the module's own `merge_port_input` rule depending on scheduling order. Driving it repeatedly until `reconfig_applied` fires is a robust way to guarantee it's eventually seen without depending on exact same-cycle timing. If this turns out to be unnecessary once you're actually running it in Bluesim (i.e. a single bare `datain(...)` call already works), simplifying to one call is a reasonable follow-up but not required.

- [ ] **Step 3: Build and run both smoke tests**

```
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkSchedulerSmokeTest b_all
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkGroupSchedulerSmokeTest b_all
```

Both must build and run to `test_success()`. Re-running Task 1's test here isn't redundant busywork — Task 2 changes files Task 1's test also imports transitively (nothing in this case, but keep both green going forward as you touch this area).

- [ ] **Step 4: Commit**

```bash
git add src/SCU/Groups/Reconfigurable_IO_3META.bsv test/Scheduler/SchedulerTest.bsv
git commit -m "feat(IO_3META): embed the scheduler, drop fragment reassembly for direct config apply"
```

---

## Task 3: Embed the scheduler in `Reconfigurable_COMPUTE_DIRECT`

Same transformation as Task 2, applied to `src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv`. Differences from `Reconfigurable_IO_3META` to preserve exactly (don't homogenize): `id` is `mkConfigReg` (not `mkReg`); `cu1`/`cu2` (`mkReconfigurableComputeUnit`) take a single-argument `set_new_config(cfg.cuN)` (no `sid` argument, unlike `mu1.set_new_config(cfg.mu1, new_id.sid)`); `output_fifo = internal_fifos[3]`; `detect_done` checks `cu1`/`cu2`/`mu1`; there's no `dbg_done_status` rule in the current file (don't add one); `accept_deq` only has two branches (accept, or drain-on-invalid-target) — it does not have IO_3META's third "drain stale wrong-SID message" branch, and there's a `$display` WARN on that drain branch (`ifndef SYNTHESIS`) that must stay.

**Files:**
- Modify: `src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv` (full rewrite)
- Test: `test/Scheduler/SchedulerTest.bsv` (add `mkComputeDirectSchedulerSmokeTest`)

- [ ] **Step 1: Write the finished `Reconfigurable_COMPUTE_DIRECT.bsv`**

Replace the entire contents of `src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv` with:

```bsv
package Reconfigurable_COMPUTE_DIRECT;

import Types::*; 
import Parameters::*; 
import Vector::*; 
import List::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMetaUnit::*;
import Configs::*; 
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import ConfigReg::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Connectable::*;
import Scheduler::*;
import SchedulerImport::*;

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_COMPUTE_DIRECT
`define DEBUG_RECONFIGURABLE_COMPUTE_DIRECT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_COMPUTE_DIRECT_DISPLAY(args) if (False) $display args
`endif

typedef 3 NUM_STAGES;

interface ReconfigurableCOMPUTE_DIRECT;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;

    method Action write_config(ReconfigurableCOMPUTE_DIRECT_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool reconfig_applied();
endinterface

(* synthesize *)
module mkReconfigurableCOMPUTE_DIRECT#(Location location) (ReconfigurableCOMPUTE_DIRECT);

    let scheduler <- mkCUScheduler(location);

    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    let output_fifo = internal_fifos[3];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkConfigReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let cu2 <- mkReconfigurableComputeUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    
    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod 
            
            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    rule detect_done if (configured && !done_sent
        && cu1.all_outputs_end_token_dequeued()
        && cu2.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued());
        scheduler.put_done();
        done_sent <= True;
    endrule

    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (scheduler.config_ready());
        let cfg = scheduler.get_next_config();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        cu1.set_new_config(cfg.cu1);
        cu2.set_new_config(cfg.cu2);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule merge_port_input;
            if (scheduler.delivery_port() matches tagged Valid .p &&& p == fromInteger(i)
                    &&& handshake_input_fifos[i].notFull) begin
                let d <- scheduler.get_delivery();
                RequestType rq = tpl_2(d);
                ChannelMessage cm = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {
                        location: rq.location, ctr: rq.ctr,
                        requester_port: rq.requester_port, target_location: rq.target_location },
                    id: rq.request_id };
                handshake_input_fifos[i].enq(pack(cm));
            end else if (frominterconnect_fifof[i].fifof.notEmpty
                    &&& is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                frominterconnect_fifof[i].fifof.deq;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler.put_request(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler.put_request(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
            end else if (frominterconnect_fifof[i].fifof.notEmpty &&& handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward if (!reconfiguring);
        if (configured) begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let msg = input_fifos[i].first;
                    let cm = as_channel_message(msg);
                    ChannelMessageBits enq_msg = msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), tpl_3(d), tpl_4(d)), id: cm.id });
                    end
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end 
            end
        end
    endrule
    
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin 
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end
            end 
        end
    endrule 

    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_COMPUTE_DIRECT_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
`ifndef SYNTHESIS
                $display("WARN CU loc=(%0d,%0d) port=%0d: draining output to Invalid target", location.x, location.y, i);
`endif
                output_fifo[i].deq;
            end
        end
    endrule

    method Action write_config(ReconfigurableCOMPUTE_DIRECT_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod
endmodule

endpackage
```

- [ ] **Step 2: Add the smoke test**

Append to `test/Scheduler/SchedulerTest.bsv`: add `import Reconfigurable_COMPUTE_DIRECT::*;` at the top (alongside the other imports), then:

```bsv
module mkComputeDirectSchedulerSmokeTest (Test);
    Location loc = Location { x: 4, y: 4 };
    ReconfigurableCOMPUTE_DIRECT grp <- mkReconfigurableCOMPUTE_DIRECT(loc);

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_CU };
    ReconfigurableCOMPUTE_DIRECT_Config cfg = ReconfigurableCOMPUTE_DIRECT_Config {
        cu1: tagged Invalid, cu2: tagged Invalid, mu1: tagged Invalid,
        id: sid0, ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };

    RequestType rq0 = RequestType {
        request_id: GlobalPortID { sid: sid0, pid: 0 },
        location: Location { x: 0, y: 0 }, ctr: 0, requester_port: 1,
        target_location: loc };

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        while (!saw_reconfig) action
            grp.recvs[0].datain(pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq0.location, ctr: rq0.ctr,
                    requester_port: rq0.requester_port, target_location: rq0.target_location },
                id: rq0.request_id }));
        endaction
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            if (!(resp matches tagged Tag_Response .r &&& r.request.request_id == rq0.request_id))
                test_failure_with_code(4);
        endaction
        test_success();
    endseq);
endmodule
```

- [ ] **Step 3: Build and run**

```
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkComputeDirectSchedulerSmokeTest b_all
```

- [ ] **Step 4: Commit**

```bash
git add src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv test/Scheduler/SchedulerTest.bsv
git commit -m "feat(COMPUTE_DIRECT): embed the scheduler, drop fragment reassembly for direct config apply"
```

---

## Task 4: Embed the scheduler in `Reconfigurable_MATMUL_0PRE_0POST`

Same transformation, applied to `src/SCU/Groups/Reconfigurable_MATMUL_0PRE_0POST.bsv`. Differences to preserve: `id` is `mkConfigReg`; `mmu1`/`cu1` both take single-argument `set_new_config`; `output_fifo = internal_fifos[2]`; there IS a `dbg_done_status` rule (mmu1/cu1) — keep it; `accept_deq` has only two branches (no third "drain stale message" branch), with the same `ifndef SYNTHESIS` WARN `$display` on the invalid-target branch; the file also has an unused `mkCommitLink` module and `as_bits_fifof` function — leave both exactly as they are (dead weight predating this refactor, out of scope).

**Files:**
- Modify: `src/SCU/Groups/Reconfigurable_MATMUL_0PRE_0POST.bsv` (full rewrite)
- Test: `test/Scheduler/SchedulerTest.bsv` (add `mkMatmulSchedulerSmokeTest`)

- [ ] **Step 1: Write the finished `Reconfigurable_MATMUL_0PRE_0POST.bsv`**

Replace the entire contents of `src/SCU/Groups/Reconfigurable_MATMUL_0PRE_0POST.bsv` with:

```bsv
package Reconfigurable_MATMUL_0PRE_0POST;

import Types::*; import Parameters::*; import ALU::*;
import Vector::*; import List::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMatmulUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import Scheduler::*;
import SchedulerImport::*;
// State typedef moved to Reconfigurable_Any.bsv

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(args) if (False) $display args
`endif

typedef 2 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableMATMUL_0PRE_0POST;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;

    method Action write_config(ReconfigurableMATMUL_0PRE_0POST_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool reconfig_applied();
endinterface

// Avoid `CommitIfc`'s `fire_when_enabled` mkConnection assertions by using an
// explicit link module (one instance per connection).
module mkCommitLink#(SendCommit#(t) s, RecvCommit#(t) r)(Empty) provisos (Bits#(t, a__));
    rule connectData;
        r.datain(s.dataout());
    endrule

    rule connectAck (r.accept());
        s.ack();
    endrule
endmodule

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

function FIFOF#(ChannelMessageBits) as_bits_fifof(FIFOF#(ChannelMessage) f);
    return interface FIFOF#(ChannelMessageBits);
        method Action enq(ChannelMessageBits x) = f.enq(unpack(x));
        method Action deq() = f.deq();
        method ChannelMessageBits first() = pack(f.first());
        method Bool notEmpty() = f.notEmpty();
        method Bool notFull() = f.notFull();
        method Action clear() = f.clear();
    endinterface;
endfunction

(* synthesize *)
module mkReconfigurableMATMUL_0PRE_0POST#(Location location) (ReconfigurableMATMUL_0PRE_0POST);

    let scheduler <- mkMMUScheduler(location);

    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    let output_fifo = internal_fifos[2];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkConfigReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    let mmu1 <- mkReconfigurableMatmulUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[1], internal_fifos[2], id, 1);

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod 
            
            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
`ifndef SYNTHESIS
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG MMU loc=(%0d,%0d) mmu1=%0d cu1=%0d",
                location.x, location.y,
                mmu1.all_outputs_end_token_dequeued(),
                cu1.all_outputs_end_token_dequeued());
`endif
    endrule

    rule detect_done if (configured && !done_sent
        && mmu1.all_outputs_end_token_dequeued()
        && cu1.all_outputs_end_token_dequeued());
        scheduler.put_done();
        done_sent <= True;
    endrule

    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (scheduler.config_ready());
        let cfg = scheduler.get_next_config();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        mmu1.set_new_config(cfg.mmu1);
        cu1.set_new_config(cfg.cu1);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule merge_port_input;
            if (scheduler.delivery_port() matches tagged Valid .p &&& p == fromInteger(i)
                    &&& handshake_input_fifos[i].notFull) begin
                let d <- scheduler.get_delivery();
                RequestType rq = tpl_2(d);
                ChannelMessage cm = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {
                        location: rq.location, ctr: rq.ctr,
                        requester_port: rq.requester_port, target_location: rq.target_location },
                    id: rq.request_id };
                handshake_input_fifos[i].enq(pack(cm));
            end else if (frominterconnect_fifof[i].fifof.notEmpty
                    &&& is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                frominterconnect_fifof[i].fifof.deq;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler.put_request(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler.put_request(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
            end else if (frominterconnect_fifof[i].fifof.notEmpty &&& handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward if (!reconfiguring);
        if (configured) begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), tpl_3(d), tpl_4(d)), id: cm.id });
                    end
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end 
            end
        end
    endrule

    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin 
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end
            end 
        end
    endrule 

    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
`ifndef SYNTHESIS
                $display("WARN MMU loc=(%0d,%0d) port=%0d: draining output to Invalid target", location.x, location.y, i);
`endif
                output_fifo[i].deq;
            end
        end
    endrule

    method Action write_config(ReconfigurableMATMUL_0PRE_0POST_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod
endmodule

endpackage
```

Note the `(* preempts = ... *)` pragma is written twice (once above `apply_scheduler_config`, once above `accept_deq`) — that mirrors the original file's own inconsistent placement (it had the pragma above `accept_deq` instead of `intercept_config_port0`) and is harmless either way since the pragma names both rule-groups explicitly; keeping both here documents the same intent unambiguously without relying on exactly where BSC happens to see it first.

- [ ] **Step 2: Add the smoke test**

Append to `test/Scheduler/SchedulerTest.bsv`: add `import Reconfigurable_MATMUL_0PRE_0POST::*;`, then:

```bsv
module mkMatmulSchedulerSmokeTest (Test);
    Location loc = Location { x: 5, y: 5 };
    ReconfigurableMATMUL_0PRE_0POST grp <- mkReconfigurableMATMUL_0PRE_0POST(loc);

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_MMU };
    ReconfigurableMATMUL_0PRE_0POST_Config cfg = ReconfigurableMATMUL_0PRE_0POST_Config {
        mmu1: tagged Invalid, cu1: tagged Invalid,
        id: sid0, ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };

    RequestType rq0 = RequestType {
        request_id: GlobalPortID { sid: sid0, pid: 0 },
        location: Location { x: 0, y: 0 }, ctr: 0, requester_port: 1,
        target_location: loc };

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        while (!saw_reconfig) action
            grp.recvs[0].datain(pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq0.location, ctr: rq0.ctr,
                    requester_port: rq0.requester_port, target_location: rq0.target_location },
                id: rq0.request_id }));
        endaction
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            if (!(resp matches tagged Tag_Response .r &&& r.request.request_id == rq0.request_id))
                test_failure_with_code(5);
        endaction
        test_success();
    endseq);
endmodule
```

- [ ] **Step 3: Build and run**

```
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkMatmulSchedulerSmokeTest b_all
```

- [ ] **Step 4: Commit**

```bash
git add src/SCU/Groups/Reconfigurable_MATMUL_0PRE_0POST.bsv test/Scheduler/SchedulerTest.bsv
git commit -m "feat(MATMUL_0PRE_0POST): embed the scheduler, drop fragment reassembly for direct config apply"
```

---

## Task 5: Embed the scheduler in `Reconfigurable_PMU_3META_COMPUTE`

Same transformation, applied to `src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv`. This group has real extra machinery unrelated to scheduling (neighbor ports, BFS request/response/dealloc/upd/req_data ports, the NoC, off-chip credit passthrough, `print_pmu_stats`) — none of that changes. Differences to preserve: `id` is plain `mkReg` (like IO_3META); offchip credit methods delegate directly to `pmu1` (no `rg_oc_rd_want` CReg snapshot trick — IO_3META's trick exists because of a specific value-method/write conflict with `io1`'s `set_new_config`; don't introduce it here since the original file doesn't have it and nothing suggests the same conflict applies to `pmu1`); the config-apply step has the extra `ingress_always_active` special case for a passthrough `Tag_Bufferize` config that must be preserved verbatim; there's a `(* descending_urgency = "intercept_config_port0, dbg_done_status" *)` pragma on the old config rule — carry the same descending_urgency (renamed) onto `apply_scheduler_config`; `accept_deq` has the full three-branch form (like IO_3META).

**Files:**
- Modify: `src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv` (full rewrite)
- Test: `test/Scheduler/SchedulerTest.bsv` (add `mkPmuSchedulerSmokeTest`)

- [ ] **Step 1: Write the finished `Reconfigurable_PMU_3META_COMPUTE.bsv`**

Replace the entire contents of `src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv` with:

```bsv
package Reconfigurable_PMU_3META_COMPUTE;

import Types::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import CommitToFIFO_DataPTarget::*;
import PMUTypes::*;
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
// State typedef moved to Reconfigurable_Any.bsv

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) if (False) $display args
`endif


function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

function FIFOF#(ChannelMessageBits) as_bits_fifof(FIFOF#(ChannelMessage) f);
    return interface FIFOF#(ChannelMessageBits);
        method Action enq(ChannelMessageBits x) = f.enq(unpack(x));
        method Action deq() = f.deq();
        method ChannelMessageBits first() = pack(f.first());
        method Bool notEmpty() = f.notEmpty();
        method Bool notFull() = f.notFull();
        method Action clear() = f.clear();
    endinterface;
endfunction

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurablePMU_3META_COMPUTE;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface RecvCommit#(ChannelMessageBits) neighbor_in;
    interface SendCommit#(DataWithPTarget) neighbor_out;

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) bfs_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) bfs_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  bfs_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      bfs_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  bfs_out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) bfs_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) bfs_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  bfs_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      bfs_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  bfs_in_req_data;
    interface Get#(PMUNocBits) bfs_noc_out;
    interface Put#(PMUNocBits) bfs_noc_in;

    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    method Action print_pmu_stats();
    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    (* always_ready *)
    method Bool reconfig_applied();

endinterface

(* synthesize *)
module mkReconfigurablePMU_3META_COMPUTE#(
        Location location,
        Location neighbor_location,
        Bit#(4) neighbor_flags_bits
    ) (ReconfigurablePMU_3META_COMPUTE);

    let scheduler <- mkPMUScheduler(location);

    Vector#(NUM_DIRS, Bool) neighbor_flags = unpack(neighbor_flags_bits);

    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    let output_fifo = internal_fifos[5];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    Int#(32) x = unpack(zeroExtend(pack(neighbor_location.x)));
    Int#(32) y = unpack(zeroExtend(pack(neighbor_location.y)));

    RecvCommitToFIFOF#(ChannelMessageBits) neighborInAdapter <- mkRecvCommitToFIFOF;
    SendCommitToFIFOF#(DataWithPTarget) neighborOutAdapter <- mkFIFOFToSendCommitDataWithPTarget;

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    let pmu1 <- mkMemoryUnit(internal_fifos[0], internal_fifos[1], id, x, y, 0, neighborInAdapter.fifof, neighborOutAdapter.fifof, neighbor_flags);

    rule drive_pmu1_credit_grants;
        pmu1.offchip_read_credit_grant(oc_rd_grant_w);
        pmu1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[4], internal_fifos[5], id, 4);

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod 
            
            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
`ifndef SYNTHESIS
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG PMC loc=(%0d,%0d) pmu=%0d mu1=%0d mu2=%0d mu3=%0d cu1=%0d",
                location.x, location.y,
                pmu1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued(),
                cu1.all_outputs_end_token_dequeued());
`endif
    endrule

    rule detect_done if (configured && !done_sent
        && pmu1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued()
        && cu1.all_outputs_end_token_dequeued());
        scheduler.put_done();
        done_sent <= True;
    endrule

    (* descending_urgency = "apply_scheduler_config, dbg_done_status" *)
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (scheduler.config_ready());
        let cfg = scheduler.get_next_config();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        pmu1.set_new_config(cfg.pmu1);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
        cu1.set_new_config(cfg.cu1);
        // A passthrough bufferize is a fixed "ingress" absorber for a
        // credit-less cross-chip stream: its producer (the source-side egress)
        // forwards data to this static location with no request/response, so the
        // input ports must accept unsolicited data (always-active, no handshake).
        Bool ingress_always_active = False;
        if (cfg.pmu1 matches tagged Valid (tagged Tag_Bufferize .bcfg) &&& bcfg.passthrough)
            ingress_always_active = True;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
            input_handshakes[i].set_always_active(ingress_always_active);
        end
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule merge_port_input;
            if (scheduler.delivery_port() matches tagged Valid .p &&& p == fromInteger(i)
                    &&& handshake_input_fifos[i].notFull) begin
                let d <- scheduler.get_delivery();
                RequestType rq = tpl_2(d);
                ChannelMessage cm = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {
                        location: rq.location, ctr: rq.ctr,
                        requester_port: rq.requester_port, target_location: rq.target_location },
                    id: rq.request_id };
                handshake_input_fifos[i].enq(pack(cm));
            end else if (frominterconnect_fifof[i].fifof.notEmpty
                    &&& is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                frominterconnect_fifof[i].fifof.deq;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler.put_request(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler.put_request(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
            end else if (frominterconnect_fifof[i].fifof.notEmpty &&& handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward if (!reconfiguring);
        if (configured) begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), tpl_3(d), tpl_4(d)), id: cm.id });
                    end
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end 
            end
        end
    endrule
    
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin 
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end
            end 
        end
    endrule 

    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Inner .data:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    interface RecvCommit neighbor_in;
        method Action datain(ChannelMessageBits data);
            neighborInAdapter.recv.datain(data);
        endmethod
        method Bool accept() = neighborInAdapter.recv.accept();
    endinterface
    interface neighbor_out = neighborOutAdapter.send;

    interface bfs_out_req_space = pmu1.pmu_out_req_space;
    interface bfs_out_rsp_space = pmu1.pmu_out_rsp_space;
    interface bfs_out_dealloc   = pmu1.pmu_out_dealloc;
    interface bfs_out_upd       = pmu1.pmu_out_upd;
    interface bfs_out_req_data  = pmu1.pmu_out_req_data;
    interface bfs_in_req_space = pmu1.pmu_in_req_space;
    interface bfs_in_rsp_space = pmu1.pmu_in_rsp_space;
    interface bfs_in_dealloc   = pmu1.pmu_in_dealloc;
    interface bfs_in_upd       = pmu1.pmu_in_upd;
    interface bfs_in_req_data  = pmu1.pmu_in_req_data;
    interface bfs_noc_out = pmu1.pmu_noc_out;
    interface bfs_noc_in  = pmu1.pmu_noc_in;

    method Action print_pmu_stats();
        pmu1.print_stats();
    endmethod

    method Bool offchip_read_credit_wanted() = pmu1.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = pmu1.offchip_write_credit_wanted();

    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

endmodule
endpackage
```

- [ ] **Step 2: Add the smoke test**

Append to `test/Scheduler/SchedulerTest.bsv`: add `import Reconfigurable_PMU_3META_COMPUTE::*;`, then:

```bsv
module mkPmuSchedulerSmokeTest (Test);
    Location loc = Location { x: 6, y: 6 };
    ReconfigurablePMU_3META_COMPUTE grp <- mkReconfigurablePMU_3META_COMPUTE(loc, Location { x: 0, y: 0 }, 0);

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_PMU };
    ReconfigurablePMU_3META_COMPUTE_Config cfg = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
        id: sid0, ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };

    RequestType rq0 = RequestType {
        request_id: GlobalPortID { sid: sid0, pid: 0 },
        location: Location { x: 0, y: 0 }, ctr: 0, requester_port: 1,
        target_location: loc };

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        while (!saw_reconfig) action
            grp.recvs[0].datain(pack(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: rq0.location, ctr: rq0.ctr,
                    requester_port: rq0.requester_port, target_location: rq0.target_location },
                id: rq0.request_id }));
        endaction
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            if (!(resp matches tagged Tag_Response .r &&& r.request.request_id == rq0.request_id))
                test_failure_with_code(6);
        endaction
        test_success();
    endseq);
endmodule
```

- [ ] **Step 3: Build and run**

```
make TOPFILE=test/Scheduler/SchedulerTest.bsv TOPMODULE=mkPmuSchedulerSmokeTest b_all
```

- [ ] **Step 4: Commit**

```bash
git add src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv test/Scheduler/SchedulerTest.bsv
git commit -m "feat(PMU_3META_COMPUTE): embed the scheduler, drop fragment reassembly for direct config apply"
```

---

## Task 6: Address requests directly to the target, not a scheduler corner

**Files:**
- Modify: `src/Handshake/HandshakeFabricBridge.bsv`
- Modify: `test/Handshake/HandshakeFabricBridgeTest.bsv` (existing test — its Leg A assertions currently check the *old* (0,0) addressing and must be updated to match)

**Interfaces:**
- Modifies: `mkHandshakeFabricBridge`'s parameter list drops `chip_w`/`chip_h` (only ever used to compute the now-deleted `scheduler_corner`).

No interconnect-level change is needed: `VCInterconnect.bsv`'s `vc_data_is_privileged` only privileges `Tag_Response`, so `Tag_Request`/`Tag_Terminate` already ride the ordinary per-(x,y,port) data path exactly like plain data — they just need to be *addressed* to the right place.

- [ ] **Step 1: Update `gen_request` (Leg A) and drop `chip_w`/`chip_h`**

In `src/Handshake/HandshakeFabricBridge.bsv`, change the module header comment and signature. Replace:

```bsv
// Bridge between one (unit, port) and its fabric router port. It carries normal data
// transparently, and additionally moves the handshake request/response control traffic
// over the interconnect:
//   - Leg A: injects each output handshake's scheduler request as a Tag_Request packet
//            addressed to the scheduler corner (0,0), stamping this unit's location and
//            output-port index (so the eventual response can be dispatched directly).
//   - Leg C: injects each input handshake's location response as a Tag_Response packet
//            addressed to the requester, and on egress takes Tag_Response packets off a
//            dedicated privileged fabric lane (fabric_get_ctrl) and delivers them to the
//            matching output handshake (by requester_port).
// Control packets (Tag_Request/Tag_Response) are credit-exempt in the interconnect, and
// take priority over data on injection so a response is never stuck behind a data stream.
// On egress, responses ride a separate output lane (fabric_get_ctrl) out of the fabric
// output unit so they are never head-of-line blocked behind a stalled data flit on
// fabric_get (which now carries only data).

import Types::*;
import Parameters::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;

module mkHandshakeFabricBridge#(
    Location loc,
    Integer p_int,
    UInt#(32) chip_w,
    UInt#(32) chip_h,
    SendCommit#(DataWithPTarget) unit_send,
    RecvCommit#(ChannelMessageBits) unit_recv,
    Vector#(NUM_PORTS, PublicOutputHandshake) all_poh,
    GetPortResponse gpr,
    RecvCommit#(DataWithTarget) fabric_recv,
    SendCommit#(ChannelMessageBits) fabric_get,
    // Dedicated privileged egress lane out of the fabric output unit, carrying only
    // Tag_Response so it bypasses head-of-line blocking behind data on fabric_get.
    SendCommit#(ChannelMessageBits) fabric_get_ctrl
) (Empty);

    // Owning-chip scheduler corner for an absolute target location: requests are
    // addressed there so the chip that contains the target maps/schedules it.
    function Tuple2#(XLoc, YLoc) scheduler_corner(Location tloc);
        UInt#(32) tx = extend(tloc.x);
        UInt#(32) ty = extend(tloc.y);
        XLoc cx = truncate((tx / chip_w) * chip_w);
        YLoc cy = truncate((ty / chip_h) * chip_h);
        return tuple2(cx, cy);
    endfunction

    PortID p = fromInteger(p_int);
```

with:

```bsv
// Bridge between one (unit, port) and its fabric router port. It carries normal data
// transparently, and additionally moves the handshake request/response control traffic
// over the interconnect:
//   - Leg A: injects each output handshake's scheduler request as a Tag_Request packet
//            addressed directly to the target's own physical location (from the
//            requester's config target), stamping this unit's location and output-port
//            index (so the eventual response can be dispatched directly). The target's
//            own embedded scheduler intercepts it from its normal fabric ingress.
//   - Leg C: injects each input handshake's location response as a Tag_Response packet
//            addressed to the requester, and on egress takes Tag_Response packets off a
//            dedicated privileged fabric lane (fabric_get_ctrl) and delivers them to the
//            matching output handshake (by requester_port).
// Control packets (Tag_Request/Tag_Response) are credit-exempt in the interconnect.
// Tag_Response additionally rides a dedicated privileged lane (fabric_get_ctrl) out of
// the fabric output unit so it is never head-of-line blocked behind a stalled data flit
// on fabric_get; Tag_Request has no such lane and rides fabric_get like ordinary data
// (see vc_data_is_privileged in VCInterconnect.bsv) -- the receiving group's own
// per-port ingress rule demuxes it from data by inspecting the message tag.

import Types::*;
import Parameters::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;

module mkHandshakeFabricBridge#(
    Location loc,
    Integer p_int,
    SendCommit#(DataWithPTarget) unit_send,
    RecvCommit#(ChannelMessageBits) unit_recv,
    Vector#(NUM_PORTS, PublicOutputHandshake) all_poh,
    GetPortResponse gpr,
    RecvCommit#(DataWithTarget) fabric_recv,
    SendCommit#(ChannelMessageBits) fabric_get,
    // Dedicated privileged egress lane out of the fabric output unit, carrying only
    // Tag_Response so it bypasses head-of-line blocking behind data on fabric_get.
    SendCommit#(ChannelMessageBits) fabric_get_ctrl
) (Empty);

    PortID p = fromInteger(p_int);
```

Then replace the `gen_request` rule body. Replace:

```bsv
    // Leg A: requester output handshake -> scheduler at (0,0).
    rule gen_request (poh.has_next_request_to_scheduler());
        let rc <- poh.get_next_request_to_scheduler();
        GlobalPortID tgt = ?;
        UInt#(8) c = 0;
        Bool terminate = False;
        Location tloc = Location { x: 0, y: 0 };
        case (rc) matches
            tagged Tag_Request .r:   begin tgt = r.request_id; c = r.ctr; tloc = r.target_location; end
            tagged Tag_Terminate .r: begin tgt = r.request_id; c = r.ctr; terminate = True; tloc = r.target_location; end
        endcase
        ChannelMessageRequestType crt = ChannelMessageRequestType { location: loc, ctr: c, requester_port: p, target_location: tloc };
        ChannelMessage cm = ChannelMessage {
            body: terminate ? tagged Tag_Terminate crt : tagged Tag_Request crt,
            id: tgt };
        // Address the request to the scheduler corner of the chip that owns the target.
        match { .corner_x, .corner_y } = scheduler_corner(tloc);
        ctrl_out.enq(DataWithTarget { x: corner_x, y: corner_y, data: pack(cm) });
    endrule
```

with:

```bsv
    // Leg A: requester output handshake -> target unit directly. The target's own
    // embedded scheduler (see Reconfigurable_IO_3META.bsv et al.) intercepts this from
    // its normal per-port fabric ingress before it reaches that port's handshake.
    rule gen_request (poh.has_next_request_to_scheduler());
        let rc <- poh.get_next_request_to_scheduler();
        GlobalPortID tgt = ?;
        UInt#(8) c = 0;
        Bool terminate = False;
        Location tloc = Location { x: 0, y: 0 };
        case (rc) matches
            tagged Tag_Request .r:   begin tgt = r.request_id; c = r.ctr; tloc = r.target_location; end
            tagged Tag_Terminate .r: begin tgt = r.request_id; c = r.ctr; terminate = True; tloc = r.target_location; end
        endcase
        ChannelMessageRequestType crt = ChannelMessageRequestType { location: loc, ctr: c, requester_port: p, target_location: tloc };
        ChannelMessage cm = ChannelMessage {
            body: terminate ? tagged Tag_Terminate crt : tagged Tag_Request crt,
            id: tgt };
        ctrl_out.enq(DataWithTarget { x: tloc.x, y: tloc.y, data: pack(cm) });
    endrule
```

- [ ] **Step 2: Update the existing bridge test's call site and Leg A assertions**

In `test/Handshake/HandshakeFabricBridgeTest.bsv`, update the module doc comment's "Leg A" bullet (drop "(0,0)"/"scheduler corner", say "directly to the target's own location"). Change the device-under-test instantiation from:

```bsv
    // ---- Device under test ----
    // Large chip dimensions so the single-chip target maps to scheduler corner (0,0).
    Empty bridge <- mkHandshakeFabricBridge(
        my_loc, 2, 100, 100,
        unit_send, unit_recv,
        all_poh, gpr,
        fabric_recv, fabric_get, fabric_get_ctrl);
```

to:

```bsv
    // ---- Device under test ----
    Empty bridge <- mkHandshakeFabricBridge(
        my_loc, 2,
        unit_send, unit_recv,
        all_poh, gpr,
        fabric_recv, fabric_get, fabric_get_ctrl);
```

Then, in the Leg A scenario, use a target location distinct from `requester_loc` so the assertion actually proves Leg A used `target_location` and not something else. Change:

```bsv
        // ---------- Leg A: output handshake request -> Tag_Request to (0,0) ----------
        action
            req_src[2].enq(tagged Tag_Request RequestType {
                request_id: target, location: requester_loc, ctr: 5, requester_port: 0,
                target_location: Location { x: 7, y: 1 } });
        endaction
        while (!fabric_in_cap.notEmpty) noAction;
        action
            let dwt = fabric_in_cap.first; fabric_in_cap.deq;
            ChannelMessage cm = unpack(dwt.data);
            $display("[%0d] Leg A injected: dest=(%0d,%0d) ", cc, dwt.x, dwt.y, fshow(cm));
            if (dwt.x != 0 || dwt.y != 0) fail("Leg A: request not addressed to (0,0)");
            if (cm.id != target) fail("Leg A: wrong target id");
            if (cm.body matches tagged Tag_Request .rq) begin
                if (rq.location != my_loc)       fail("Leg A: requester location not stamped");
                if (rq.requester_port != 2)      fail("Leg A: requester_port not stamped to bridge port");
                if (rq.ctr != 5)                 fail("Leg A: ctr not preserved");
            end else
                fail("Leg A: body is not Tag_Request");
            $display("[%0d] PASS Leg A: request injected to scheduler corner", cc);
        endaction
```

to:

```bsv
        // ---------- Leg A: output handshake request -> Tag_Request to the target ----------
        Location target_phys_loc = Location { x: 9, y: 4 }; // distinct from requester_loc
        action
            req_src[2].enq(tagged Tag_Request RequestType {
                request_id: target, location: requester_loc, ctr: 5, requester_port: 0,
                target_location: target_phys_loc });
        endaction
        while (!fabric_in_cap.notEmpty) noAction;
        action
            let dwt = fabric_in_cap.first; fabric_in_cap.deq;
            ChannelMessage cm = unpack(dwt.data);
            $display("[%0d] Leg A injected: dest=(%0d,%0d) ", cc, dwt.x, dwt.y, fshow(cm));
            if (dwt.x != target_phys_loc.x || dwt.y != target_phys_loc.y) fail("Leg A: request not addressed to the target's location");
            if (cm.id != target) fail("Leg A: wrong target id");
            if (cm.body matches tagged Tag_Request .rq) begin
                if (rq.location != my_loc)       fail("Leg A: requester location not stamped");
                if (rq.requester_port != 2)      fail("Leg A: requester_port not stamped to bridge port");
                if (rq.ctr != 5)                 fail("Leg A: ctr not preserved");
            end else
                fail("Leg A: body is not Tag_Request");
            $display("[%0d] PASS Leg A: request injected directly to the target", cc);
        endaction
```

(`target_phys_loc` is declared as a `seq`-step local `action`-adjacent statement here for locality; if `bsc` rejects a bare declaration between `seq` steps, hoist it up next to the other `Location` declarations near the top of the module instead — mechanically the same thing, just moved.)

- [ ] **Step 3: Build and run**

```
make TOPFILE=test/Handshake/HandshakeFabricBridgeTest.bsv TOPMODULE=mkHandshakeFabricBridgeTest b_all
```

Confirm it prints `=== ALL TESTS PASSED ===` and exits 0 (not the timeout/fail path).

- [ ] **Step 4: Commit**

```bash
git add src/Handshake/HandshakeFabricBridge.bsv test/Handshake/HandshakeFabricBridgeTest.bsv
git commit -m "fix(HandshakeFabricBridge): address requests to the target directly, not a scheduler corner"
```

---

## Task 7: Remove central-scheduler plumbing from `ModernHeteroSystem` and `MultiChipSystem`

This is the task that actually satisfies "no scheduling logic in `mkModernHeteroSystem`". It depends on Tasks 2-6 (every group must already do its own scheduling and accept directly-addressed requests) — do not run it before those land, or the system will compile but never schedule anything (nothing would ever call each unit's own `write_config`/`start`, and requests would still be addressed by the old bridge).

**Files:**
- Modify: `src/System/ModernHeteroSystem.bsv` (remove scheduling interface/logic; simplify `mkModernHeteroSystemTest`)
- Modify: `src/System/MultiChipSystem.bsv` (mirror the interface simplification; simplify `mkMultiChipSystemTest`)

**Interfaces:**
- `ModernHeteroSystem` loses `sched_io`/`sched_compute`/`sched_matmul`/`sched_pmu` and gains `method Action write_config(AnyGroupConfig cfg); method Action start(); method Bool is_finished();` — each of these is pure fan-out/fan-in over the four unit vectors (no scheduling decision).
- `MultiChipSystem` mirrors the same three methods, fanning out over its chip vector; loses `sched_io`/`sched_compute`/`sched_matmul`/`sched_pmu` and the `chip_of`/placement-routing logic in its test (no longer needed: every chip's units self-filter by placement already).

- [ ] **Step 1: Simplify `ModernHeteroSystem`'s interface and remove scheduler instantiation/routing**

In `src/System/ModernHeteroSystem.bsv`:

Replace the interface's scheduler fields:

```bsv
interface ModernHeteroSystem;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    interface Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched_io;
    interface Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) sched_compute;
    interface Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) sched_matmul;
    interface Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) sched_pmu;
    method Bool is_initialized;
```

with:

```bsv
interface ModernHeteroSystem;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
    method Bool is_initialized;
```

Delete the top-level (pre-module) dead-code duplicate:

```bsv
function FIFOF#(Bool) get_done_io(ReconfigurableIO_3META x) = x.done;
function FIFOF#(Bool) get_done_cu(ReconfigurableCOMPUTE_DIRECT x) = x.done;
function FIFOF#(Bool) get_done_mmu(ReconfigurableMATMUL_0PRE_0POST x) = x.done;
function FIFOF#(Bool) get_done_pmu(ReconfigurablePMU_3META_COMPUTE x) = x.done;
```

(this copy sits before `mkModernHeteroSystem` and was already unused — the module has its own copy, deleted next) and drop `import Scheduler::*;`/`import SchedulerImport::*;` (no longer referenced) and `import SynthSchedulerSubs_IO::*; import SynthSchedulerSubs_GRID::*; import SynthSchedulerSubs_PMU::*;` (these existed to pre-build synthesized sub-schedulers for `mkSchedulerCore`'s old multi-resource callers; confirm via `grep -rn "SynthSchedulerSubs" src test` that nothing else uses them before deleting the import lines — the files themselves can stay for now, just stop importing them here).

Inside `mkModernHeteroSystem`, delete the second copy of the done-getters (now fully unused now that each group's own `detect_done` rule talks directly to its own embedded scheduler):

```bsv
    // Done signal vectors from group units
    function FIFOF#(Bool) get_done_io(ReconfigurableIO_3META x) = x.done;
    function FIFOF#(Bool) get_done_cu(ReconfigurableCOMPUTE_DIRECT x) = x.done;
    function FIFOF#(Bool) get_done_mmu(ReconfigurableMATMUL_0PRE_0POST x) = x.done;
    function FIFOF#(Bool) get_done_pmu(ReconfigurablePMU_3META_COMPUTE x) = x.done;

```

Delete the request-demux block (its only consumer, the central schedulers, is gone):

```bsv
    // Scheduler request FIFOs (from output handshakes, demuxed by compute type)
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_io <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_cu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mmu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_pmu <- mkPipelineFIFOF;

    function GlobalPortID request_id_of(RequestChannel rc);
        GlobalPortID p = ?;
        case (rc) matches
            tagged Tag_Request .rq: p = rq.request_id;
            tagged Tag_Terminate .rq: p = rq.request_id;
        endcase
        return p;
    endfunction

    function Location request_loc_of(RequestChannel rc);
        Location l = ?;
        case (rc) matches
            tagged Tag_Request .rq: l = rq.location;
            tagged Tag_Terminate .rq: l = rq.location;
        endcase
        return l;
    endfunction

    rule demux_requests if (requests_all.notEmpty);
        let t = requests_all.first;
        let rc = tpl_2(t);
        let id = request_id_of(rc);
        case (id.sid.compute_type) matches
            ComputeType_IO: begin if (requests_io.notFull) begin requests_io.enq(t); requests_all.deq; end end
            ComputeType_CU: begin if (requests_cu.notFull) begin requests_cu.enq(t); requests_all.deq; end end
            ComputeType_MU: begin requests_all.deq; end
            ComputeType_MMU: begin if (requests_mmu.notFull) begin requests_mmu.enq(t); requests_all.deq; end end
            ComputeType_PMU: begin if (requests_pmu.notFull) begin requests_pmu.enq(t); requests_all.deq; end end
            default: begin requests_all.deq; end
        endcase
    endrule

```

Delete the four scheduler instantiations and their fabric-out/feed/done plumbing:

```bsv
    // Schedulers (using mkSchedulerCore with pre-built synth sub-modules)
    let scheduler_io <- mkIOScheduler(x_off, y_off);
    let scheduler_compute <- mkCUScheduler(x_off, y_off);
    let scheduler_matmul <- mkMMUScheduler(x_off, y_off);
    let scheduler_pmu <- mkPMUScheduler(x_off, y_off);

    // Fabric-out FIFOs: scheduler request messages to inject at (0,0)
    FIFOF#(DataWithTarget) fabric_out_io <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_cu <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_mmu <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_pmu <- mkPipelineFIFOF;

    rule put_scheduler_io_to_fabric;
        let dwt <- scheduler_io.to_fabric();
        fabric_out_io.enq(dwt);
    endrule 
    rule put_scheduler_compute_to_fabric;
        let dwt <- scheduler_compute.to_fabric();
        fabric_out_cu.enq(dwt);
    endrule 
    rule put_scheduler_matmul_to_fabric;
        let dwt <- scheduler_matmul.to_fabric();
        fabric_out_mmu.enq(dwt);
    endrule 
    rule put_scheduler_pmu_to_fabric;
        let dwt <- scheduler_pmu.to_fabric();
        fabric_out_pmu.enq(dwt);
    endrule 

    rule feed_requests_io;
        scheduler_io.put_request(requests_io.first);
        requests_io.deq;
    endrule
    rule feed_requests_cu;
        scheduler_compute.put_request(requests_cu.first);
        requests_cu.deq;
    endrule
    rule feed_requests_mmu;
        scheduler_matmul.put_request(requests_mmu.first);
        requests_mmu.deq;
    endrule
    rule feed_requests_pmu;
        scheduler_pmu.put_request(requests_pmu.first);
        requests_pmu.deq;
    endrule

    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        rule put_done_io;
            let done <- toGet(io_units[i].done).get();
            scheduler_io.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        rule put_done_compute;
            let done <- toGet(compute_units[i].done).get();
            scheduler_compute.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        rule put_done_matmul;
            let done <- toGet(matmul_units[i].done).get();
            scheduler_matmul.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        rule put_done_pmu;
            let done <- toGet(pmu_units[i].done).get();
            scheduler_pmu.dones[i].put_done();
        endrule 
    end

```

- [ ] **Step 2: Update the fabric-bridge wiring loops for Task 6's signature change**

In each of the four `for` loops that call `mkHandshakeFabricBridge(loc, p, chip_w, chip_h, ...)`, drop the `chip_w, chip_h` arguments (e.g. for IO: `mkHandshakeFabricBridge(loc, p, chip_w, chip_h, io_units[i].sends[p], io_units[i].recvs[p], ...)` becomes `mkHandshakeFabricBridge(loc, p, io_units[i].sends[p], io_units[i].recvs[p], ...)`), for all four unit-type loops (IO, CU, MMU, PMU). `chip_w`/`chip_h` themselves (`UInt#(32) chip_w = ...; UInt#(32) chip_h = ...;`) become unused after this — delete those two declarations too.

- [ ] **Step 3: Delete the scheduler-ingress arbiter and fabric-injection arbiter**

Delete:

```bsv
    // Fabric injection at (0,0): arbitrate all scheduler fabric_out FIFOs
    FIFO_Nto1_IFC#(4, DataWithTarget) fabric_inject_arb <- mkFIFO_Nto1;
    mkConnection(toGet(fabric_out_io),  toPut(fabric_inject_arb.inputs_fifo[0]));
    mkConnection(toGet(fabric_out_cu),  toPut(fabric_inject_arb.inputs_fifo[1]));
    mkConnection(toGet(fabric_out_mmu), toPut(fabric_inject_arb.inputs_fifo[2]));
    mkConnection(toGet(fabric_out_pmu), toPut(fabric_inject_arb.inputs_fifo[3]));

    rule inject_to_fabric if (fabric_inject_arb.out.notEmpty);
        let dwt = fabric_inject_arb.out.first;
        ChannelMessage cm = unpack(dwt.data);
        PortID pid = cm.id.pid;
        vc_interconnect.recv[0][0][pid].datain(dwt);
    endrule

    rule inject_to_fabric_ack if (fabric_inject_arb.out.notEmpty);
        let dwt = fabric_inject_arb.out.first;
        ChannelMessage cm = unpack(dwt.data);
        PortID pid = cm.id.pid;
        if (vc_interconnect.recv[0][0][pid].accept())
            fabric_inject_arb.out.deq;
    endrule

    Integer base_io  = 0;
    Integer base_cu  = n_io;
    Integer base_mmu = n_io + n_cu;
    Integer base_pmu = n_io + n_cu + n_mmu;

    // Scheduler ingress: handshake requests now arrive over the fabric, addressed to the
    // (0,0) corner. Eject them from every VC at (0,0), then feed the existing compute_type
    // demux. Requests and responses between units are handled by the per-port fabric bridges.
    FIFO_Nto1_IFC#(NUM_PORTS, Tuple2#(Location, RequestChannel)) sched_ingress_arb <- mkFIFO_Nto1;
    for (Integer p = 0; p < n_ports; p = p + 1) begin
        rule read_sched_ingress;
            let raw = vc_interconnect.get[0][0][p].dataout();
            ChannelMessage cm = unpack(raw);
            case (cm.body) matches
                tagged Tag_Request .rq: begin
                    sched_ingress_arb.inputs_fifo[p].enq(tuple2(rq.location,
                        tagged Tag_Request RequestType { request_id: cm.id, location: rq.location, ctr: rq.ctr, requester_port: rq.requester_port, target_location: rq.target_location }));
                    vc_interconnect.get[0][0][p].ack();
                end
                tagged Tag_Terminate .rq: begin
                    sched_ingress_arb.inputs_fifo[p].enq(tuple2(rq.location,
                        tagged Tag_Terminate RequestType { request_id: cm.id, location: rq.location, ctr: rq.ctr, requester_port: rq.requester_port, target_location: rq.target_location }));
                    vc_interconnect.get[0][0][p].ack();
                end
                default: begin
                    // Unexpected at the scheduler corner; drop to avoid blocking the egress.
                    vc_interconnect.get[0][0][p].ack();
                end
            endcase
        endrule
    end
    rule fwd_requests;
        requests_all.enq(sched_ingress_arb.out.first);
        sched_ingress_arb.out.deq;
    endrule

```

(`base_io`/`base_cu`/`base_mmu`/`base_pmu` were only used as documentation-by-naming for the ingress arbitration above and aren't referenced anywhere else — confirm with `grep -n "base_io\|base_cu\|base_mmu\|base_pmu"` before/after to be sure, then delete them too.)

- [ ] **Step 4: Add the `write_config`/`start`/`is_finished` fan-out methods and update the interface assignments**

Replace:

```bsv
    interface decoder = instruction_decoder;
    interface sched_io = scheduler_io;
    interface sched_compute = scheduler_compute;
    interface sched_matmul = scheduler_matmul;
    interface sched_pmu = scheduler_pmu;
```

with:

```bsv
    interface decoder = instruction_decoder;

    method Action write_config(AnyGroupConfig cfg);
        case (cfg) matches
            tagged Tag_IO_3META .c:
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(c, c.ready);
            tagged Tag_COMPUTE_DIRECT .c:
                for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].write_config(c, c.ready);
            tagged Tag_MATMUL_0PRE_0POST .c:
                for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].write_config(c, c.ready);
            tagged Tag_PMU_3META_COMPUTE .c:
                for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].write_config(c, c.ready);
            tagged Tag_META_CHAIN_3 .c:
                noAction;
        endcase
    endmethod

    method Action start();
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].start();
    endmethod

    method Bool is_finished();
        Bool b = True;
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) b = b && io_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) b = b && compute_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) b = b && matmul_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) b = b && pmu_units[i].is_finished();
        return b;
    endmethod
```

- [ ] **Step 5: Simplify `mkModernHeteroSystemTest`**

Replace:

```bsv
    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            case (cfg) matches
                tagged Tag_IO_3META .c:
                    sys.sched_io.write_config(c, c.ready);
                tagged Tag_COMPUTE_DIRECT .c:
                    sys.sched_compute.write_config(c, c.ready);
                tagged Tag_META_CHAIN_3 .c:
                    noAction;
                tagged Tag_MATMUL_0PRE_0POST .c:
                    sys.sched_matmul.write_config(c, c.ready);
                tagged Tag_PMU_3META_COMPUTE .c:
                    sys.sched_pmu.write_config(c, c.ready);
            endcase
        endaction

        action
            sys.sched_io.start();
            sys.sched_compute.start();
            sys.sched_matmul.start();
            sys.sched_pmu.start();
        endaction

        await(sys.sched_io.is_finished
           && sys.sched_compute.is_finished
           && sys.sched_matmul.is_finished
           && sys.sched_pmu.is_finished);
```

with:

```bsv
    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            sys.write_config(cfg);
        endaction

        sys.start();

        await(sys.is_finished);
```

- [ ] **Step 6: Mirror the simplification in `MultiChipSystem.bsv`**

Replace the interface:

```bsv
interface MultiChipSystem;
    interface Vector#(NUM_CHIPS, InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS)) decoders;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config)) sched_io;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config)) sched_compute;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config)) sched_matmul;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config)) sched_pmu;
    method Bool is_initialized;
    method Action print_all_pmu_stats();
endinterface
```

with:

```bsv
interface MultiChipSystem;
    interface Vector#(NUM_CHIPS, InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS)) decoders;
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
    method Bool is_initialized;
    method Action print_all_pmu_stats();
endinterface
```

Drop `import Scheduler::*;` (no longer referenced). Replace the interface-fanout helpers and assignments:

```bsv
    function InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) f_dec(ModernHeteroSystem s) = s.decoder;
    function Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) f_sio(ModernHeteroSystem s) = s.sched_io;
    function Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) f_scu(ModernHeteroSystem s) = s.sched_compute;
    function Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) f_smmu(ModernHeteroSystem s) = s.sched_matmul;
    function Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) f_spmu(ModernHeteroSystem s) = s.sched_pmu;

    interface decoders      = map(f_dec, chips);
    interface sched_io      = map(f_sio, chips);
    interface sched_compute = map(f_scu, chips);
    interface sched_matmul  = map(f_smmu, chips);
    interface sched_pmu     = map(f_spmu, chips);
```

with:

```bsv
    function InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) f_dec(ModernHeteroSystem s) = s.decoder;

    interface decoders = map(f_dec, chips);

    method Action write_config(AnyGroupConfig cfg);
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            chips[c].write_config(cfg);
    endmethod

    method Action start();
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            chips[c].start();
    endmethod

    method Bool is_finished();
        Bool b = True;
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            b = b && chips[c].is_finished();
        return b;
    endmethod
```

- [ ] **Step 7: Simplify `mkMultiChipSystemTest`**

Replace the whole `chip_of`/`all_finished`/instruction-loading block:

```bsv
    // Owning chip index for an absolute placement (column-major chip grid).
    function UInt#(32) chip_of(Maybe#(Location) mloc);
        Location l = fromMaybe(Location { x: 0, y: 0 }, mloc);
        UInt#(32) cx = extend(l.x) / fromInteger(valueOf(HETERO_IC_WIDTH));
        UInt#(32) cy = extend(l.y) / fromInteger(valueOf(HETERO_IC_HEIGHT));
        return cy * fromInteger(valueOf(CHIPS_X)) + cx;
    endfunction

    function Bool all_finished();
        Bool b = True;
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            b = b && sys.sched_io[c].is_finished
                  && sys.sched_compute[c].is_finished
                  && sys.sched_matmul[c].is_finished
                  && sys.sched_pmu[c].is_finished;
        return b;
    endfunction

    mkAutoFSM(seq
        while (sys.decoders[0].hasMore) action
            let cfg <- sys.decoders[0].readInstruction();
            case (cfg) matches
                tagged Tag_IO_3META .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_io[ci].write_config(c, c.ready);
                tagged Tag_COMPUTE_DIRECT .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_compute[ci].write_config(c, c.ready);
                tagged Tag_META_CHAIN_3 .c:
                    noAction;
                tagged Tag_MATMUL_0PRE_0POST .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_matmul[ci].write_config(c, c.ready);
                tagged Tag_PMU_3META_COMPUTE .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_pmu[ci].write_config(c, c.ready);
            endcase
        endaction

        action
            for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1) begin
                sys.sched_io[c].start();
                sys.sched_compute[c].start();
                sys.sched_matmul[c].start();
                sys.sched_pmu[c].start();
            end
        endaction

        await(all_finished());
```

with:

```bsv
    mkAutoFSM(seq
        while (sys.decoders[0].hasMore) action
            let cfg <- sys.decoders[0].readInstruction();
            sys.write_config(cfg);
        endaction

        sys.start();

        await(sys.is_finished);
```

`write_config`/`start` broadcasting to every chip and letting each chip's own units self-filter by placement (Task 1) makes the old `chip_of()` column-major routing math unnecessary — a chip whose units don't own a given instruction's placement just ignores it, exactly like a single chip's four unit vectors already do for compute type.

- [ ] **Step 8: Build**

Neither of these two files has a narrow standalone test — `ModernHeteroSystemTest`/`MultiChipSystemTest` pull in the whole interconnect/PMU/off-chip-credit stack, so building them is itself the verification (and is expected to be slow — `mkMultiChipSystemTest` is separately marked `[timeout_minutes=5]` in the source):

```
make TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest b_all
make TOPFILE=src/System/MultiChipSystem.bsv TOPMODULE=mkMultiChipSystemTest b_all
```

Get both compiling clean first (fix any straggler references to `sched_*`/`Scheduler::*`/`done`/`get_done_*` you find along the way — this file is large and the deletions above are not guaranteed exhaustive). Whether they *run* correctly to completion depends on there being a real instruction stream available (`mkMultiChipSystemTest`'s own header comment describes a two-step flow via `test/Programs/OverlapMultiChip.bsv`) — getting a clean compile is the required bar for this task; if you can also get a run to complete, that's a bonus confirmation, not a requirement.

> **Note added by the final whole-branch review:** a compile-clean build of either test is a real result (the plan's stated goal, "no scheduling logic in `mkModernHeteroSystem`," only requires this), but be aware a *run* of either can currently pass **vacuously** even with a real instruction stream, given `NUM_IO`/`NUM_CU`/`NUM_PMU` downsized to `1` and no placement-matched program available: `write_config` silently drops configs whose placement matches no unit (no diagnostic), and `is_finished` is trivially true once `started` with nothing dispatched. A green run is not yet evidence of working multi-unit execution — see "Known limitations, accepted for now" for the follow-up work this implies. Do not read "the compile-only bar was met" as "the system was proven to run."

- [ ] **Step 9: Commit**

```bash
git add src/System/ModernHeteroSystem.bsv src/System/MultiChipSystem.bsv
git commit -m "refactor(System): remove central-scheduler plumbing, broadcast write_config/start to units"
```

---

## Task 8: Delete the scheduler tests that test removed behavior

`test/Scheduler/NewSchedulerTest.bsv`, `SchedulerLocationTest.bsv`, `SchedulerRequestRoutingTest.bsv`, and `SchedulerStaleRequestDestTest.bsv` all instantiate the old multi-resource `mkScheduler`/`Scheduler#(num_resources, num_slots, config_type)` and test behavior that no longer exists once every scheduler is single-resource (N-resource pooling, location-to-resource-index dispatch, stale-request-to-a-different-resource handling). There is nothing to salvage — the behavior they cover is gone by design, not by accident.

**Files:**
- Delete: `test/Scheduler/NewSchedulerTest.bsv`
- Delete: `test/Scheduler/SchedulerLocationTest.bsv`
- Delete: `test/Scheduler/SchedulerRequestRoutingTest.bsv`
- Delete: `test/Scheduler/SchedulerStaleRequestDestTest.bsv`

- [ ] **Step 1: Confirm nothing else references them**

```bash
grep -rln "NewSchedulerTest\|SchedulerLocationTest\|SchedulerRequestRoutingTest\|SchedulerStaleRequestDestTest" --include="*.bsv" --include="Makefile" --include="*.mk" .
```

Expect only the files themselves (and possibly the `Makefile`/docs mentioning them by test name, not by BSV import). If a Makefile target references one of these `TOPFILE`s by name, remove that target too.

- [ ] **Step 2: Delete**

```bash
git rm test/Scheduler/NewSchedulerTest.bsv test/Scheduler/SchedulerLocationTest.bsv test/Scheduler/SchedulerRequestRoutingTest.bsv test/Scheduler/SchedulerStaleRequestDestTest.bsv
```

- [ ] **Step 3: Commit**

```bash
git commit -m "test(Scheduler): delete tests for the removed multi-resource scheduler"
```

---

## Known limitations, accepted for now

Three related, latent issues in the scheduler-embedding mechanism were found during the review process (task-level and final whole-branch). All three are accepted as known limitations for now rather than redesigned mid-migration, and are bundled into **one follow-up pass** across all four group files plus `Scheduler.bsv` — do not fix any of them piecemeal in a later unrelated task.

**1. `merge_port_input` cross-port starvation.** `merge_port_input`'s `NUM_PORTS` per-port rule instances (Tasks 2-5) all conditionally call the single shared `scheduler.put_request` method. BSC cannot prove their guards are mutually exclusive at the value level, so it imposes strict unconditional rule-order priority (port 0 beats port 1 beats port 2 beats port 3) on the *whole rule*, not just the `put_request` call — confirmed by compiling `Reconfigurable_IO_3META.bsv` and inspecting the generated `.sched` file's "Blocking rules" for each `merge_port_input_i`. Effect: sustained traffic on a lower-numbered port can completely starve *all* forwarding (not just scheduler requests — plain data too) on every higher-numbered port, every cycle this holds. This was found during Task 2's review loop, confirmed present in the original implementation (not a fix-round regression), and is structurally identical across Tasks 2-5 since they all use the same `merge_port_input` shape. The final whole-branch review independently re-confirmed this is described exactly right and present identically in all four groups.

**2. Unbuffered scheduler config pulse can silently drop a dispatched config.** `Scheduler#(num_slots, config_type)`'s `config_ready()`/`get_next_config()` (`src/Scheduler/Scheduler.bsv`) are a single-cycle pulse (`w_next_config`/`config_ready_pulse`), not buffered — the old fragment-reassembly path this replaced was implicitly safe because its source was a FIFO (a blocked consumer just back-pressured); the pulse interface has no such backpressure. If the embedding group's `apply_scheduler_config` rule can't fire in that exact cycle, the dispatched config is silently lost forever — the scheduler has already marked that slot `resource_busy`/`presently_mapped` and will never re-offer it. Task 5 (`Reconfigurable_PMU_3META_COMPUTE.bsv`) hit this deterministically because `pmu1`'s ~640-cycle boot-time table-init unconditionally gates `set_new_config`, and fixed it locally with a `pending_config` one-deep cache register (mirroring `pending_delivery`/`detect_delivery`) that defers `apply_scheduler_config`'s entire body atomically until the sub-unit is ready.

The final whole-branch review sharpened the trigger condition beyond what this section originally said: it's not just "a port handshake not being `Idle`" — the compiled `.sched` predicate for `apply_scheduler_config` in **all four** groups requires *all four* `input_handshakes[i]` to be `Idle` **and** *all four* `output_handshakes[i]` to be reconfigurable (`RDY_reconfigure`) simultaneously in the pulse cycle, regardless of which ports the incoming stream actually uses — a materially wider trigger surface than a single port's state. It is still not deterministically triggered by any current test (no test performs a second reconfiguration of the same group), so this remains latent rather than active, but the follow-up pass should treat it as more exposed than originally described.

**3. Request delivery has no backpressure isolation from plain data at group ingress (found only by the final whole-branch review).** Before this migration, `Tag_Request`/`Tag_Terminate` were addressed to a shared `(0,0)` scheduler corner, where a dedicated ingress popped them unconditionally every cycle — they could never queue behind data. Now they ride each group's ordinary per-port `frominterconnect_fifof[i]` ingress, exactly like plain data (confirmed correct for *routing* purposes: `vc_data_is_privileged` in `VCInterconnect.bsv` only privileges `Tag_Response`). But `mkInputHandshake`'s `handle_request` neither forwards nor dequeues a plain-data message addressed to a SID the port isn't currently configured for while `Idle` — so a stray/unmatched data flit can become permanently stuck at the head of a port's ingress, which then permanently blocks any `Tag_Request` queued behind it on that same port from ever reaching the embedded scheduler, i.e. that port's group can never be (re)configured through it. This is not reachable under a well-formed handshake protocol (a request always precedes its own data on a given port), and interacts with limitation 1 above (a busy port 0 already blocks ports 1-3's request paths entirely under the accepted starvation limitation). The per-group comments describing this addressing decision were corrected (in the final-review fix pass) to stop overclaiming general safety — they now explicitly note the lack of structural backpressure isolation and point back to this section.

**Follow-up pass scope (all three together):** use a per-group N-to-1 arbiter (`mkFIFO_Nto1` from `src/System/FIFONto1.bsv`, the same pattern the old central scheduler used for its own multi-port ingress) to decouple each port's "detect a scheduler request" action from the shared `put_request` call, removing limitation 1; hold `Scheduler.bsv`'s `w_next_config` as a `Reg` (cleared only once actually consumed) instead of a `Wire`, removing limitation 2 at the root and making PMU's per-file `pending_config` cache unnecessary; and either give scheduler-request traffic its own bypass path per port or demux it into a small dedicated FIFO in the bridge's egress (mirroring what `fabric_get_ctrl` already does for `Tag_Response`), removing limitation 3. Add a two-stream reconfiguration smoke test on at least one group as part of this pass — it's the cheapest test that would exercise limitation 2 at all, and nothing currently does.

**Also noted by the final whole-branch review, not part of the three limitations above but relevant to how much confidence to place in "compiles clean":** with `NUM_IO`/`NUM_CU`/`NUM_PMU` downsized to `1` and no `instructions.hex`/placement-matched test program available, `mkModernHeteroSystemTest` and `mkMultiChipSystemTest` can pass *vacuously* (`write_config` silently drops non-matching placements with no diagnostic, and `is_finished` is trivially true once `started` with no work dispatched) — so a green run of either is not yet evidence that multi-group or multi-chip execution actually works, only that it compiles and links. Restoring real multi-unit coverage (a non-vacuous test harness, a placement-matched instruction stream, and reverting the downsizing decision explicitly rather than by accident) is separate follow-up work from the three limitations above, tracked here so it isn't lost.

## Deliberately not in this plan

- **`test/System/{SimpleIOSystem,SimpleMetaSystem,SimplePMU3MetaComputeSystem}.bsv`, `test/System/ModernHeteroSystem_Divided.bsv`.** These are standalone single-group-type test harnesses that each build their own private central scheduler via the old `mkScheduler(...)`/3-parameter `Scheduler#(...)`. They're sizeable, independent systems in their own right (not wiring `ModernHeteroSystem` at all), so updating them is its own scoped piece of work, not a mechanical extension of Task 7 — plan that separately once Tasks 1-8 are green and it's clear whether these harnesses are still wanted at all (vs. superseded by the per-group smoke tests added in Tasks 1-5).
- **`Reconfigurable_META_CHAIN_3.bsv` / `Reconfigurable_META_CHAIN_3_Top.bsv`.** `NUM_MU` is `0` (`ModernHeteroSystemImports.bsv`) and `ModernHeteroSystem.bsv` never instantiates this group type, so it's currently dead weight in the live system. Leave it on the old fragment-interception design for now — migrating it is only worth doing if/when it's actually wired back in.
- **Fragment machinery removal (`splitReconfigToFragments`/`MaxReconfigFragments`/`ReconfigFragmentBits`/`Tag_Reconfig_Fragment`).** Blocked on more than this plan's scope: `Reconfigurable_META_CHAIN_3.bsv` (above) still uses it, and `test/Interconnect/IOtoICThroughputTest.bsv` directly constructs fragments to test the *interconnect's* ability to carry fragmented control traffic — a legitimate, separate concern from group-level scheduling. Don't remove any of this until both of those are dealt with; until then it's simply unused by the four migrated groups, not dead.
- **`res/Include_Makefile.mk` / named `Makefile` targets.** Nothing in this plan needs a new named target (`make TOPFILE=... TOPMODULE=... b_all` works ad hoc) — add one only if you find yourself typing the same invocation repeatedly.
