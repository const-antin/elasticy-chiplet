import Scheduler::*;
import Stack::*;
import Vector::*;
import BuildVector::*;
import FIFO::*;
import ActivityTypes::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import Reconfigurable_Any::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;

typedef 4 NUM_TEST_RESOURCES;
typedef 10 NUM_TEST_SLOTS;

// Test: Location-aware scheduling with per-resource stacks and timestamp priority.
//
// Layout: 4 META resources at (2,0), (2,1), (2,2), (2,3)
//
// Configs pushed (in order, so timestamps are 0,1,2,3,4,5):
//   Slot 0: tagged to (2,0), ready  -> per_resource_ready[0]  ts=0
//   Slot 1: tagged to (2,0), ready  -> per_resource_ready[0]  ts=1  (LIFO: on top of slot 0)
//   Slot 2: tagged to (2,1), ready  -> per_resource_ready[1]  ts=2
//   Slot 3: tagged to (2,2), ready  -> per_resource_ready[2]  ts=3
//   Slot 4: untagged, ready         -> global_ready            ts=4
//   Slot 5: untagged, ready         -> global_ready            ts=5  (LIFO: on top of slot 4)
//
// Expected scheduling order (all resources start inactive):
//   1. slot 5 (global ts=5 > best tagged ts=3) -> first inactive resource
//   2. slot 4 (global ts=4 > best remaining tagged ts=3) -> next inactive resource
//   3. slot 3 (tagged, ts=3, resource 2, no global left) -> resource 2
//   4. slot 2 or slot 1 depending on which resources are inactive
//   ... after ~32 cycles of inactivity, remaining tagged instructions schedule on their resources

module mkSchedulerLocationTest (Test);

    // 4 META resources at column 2, rows 0-3: (2,0), (2,1), (2,2), (2,3)
    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        vec(tuple2(2, 0), tuple2(2, 1), tuple2(2, 2), tuple2(2, 3)),
        ComputeType_MU
    );

    // Drain allocation, startreading, invalidation, and preemption FIFOs
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1) begin
        rule drain_alloc;
            let t = scheduler.requests_to_allocate_fifos[i].first;
            scheduler.requests_to_allocate_fifos[i].deq;
            $display("[%0t] ALLOC: stream %0d -> resource %0d", $time, tpl_1(t).id.id, i);
        endrule
    end
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        rule drain_stp_sr;
            scheduler.startreading_to_preemption_table_fifos[p].deq;
        endrule
        rule drain_stp_fwd;
            scheduler.requests_to_preemption_table_fifos[p].deq;
        endrule
    end
    rule drain_inv;
        scheduler.invalidate_target_fifo.deq;
    endrule

    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    rule count_cycles;
        cycle_count <= cycle_count + 1;
    endrule

    function ReconfigurableMETA_CHAIN_3_Config make_config(UInt#(16) slot_id, Maybe#(Location) placement, Bool ready);
        ReconfigurableMETA_CHAIN_3_Config cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(
            StreamID { id: slot_id, compute_type: ComputeType_MU }
        );
        cfg.ready = ready;
        cfg.placement = placement;
        return cfg;
    endfunction

    mkAutoFSM(
        seq
            $display("=== Location-Aware Scheduler Test ===");
            $display("Resources at (2,0), (2,1), (2,2), (2,3)");
            $display("");

            // --- Program instructions ---
            $display("--- Programming instructions ---");

            // Slot 0: tagged to resource 0 at (2,0)
            action
                let cfg = make_config(0, tagged Valid Location { x: 2, y: 0 }, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 0: tagged (2,0), ready");
            endaction

            // Slot 1: tagged to resource 0 at (2,0) -- same resource, LIFO on top of slot 0
            action
                let cfg = make_config(1, tagged Valid Location { x: 2, y: 0 }, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 1: tagged (2,0), ready");
            endaction

            // Slot 2: tagged to resource 1 at (2,1)
            action
                let cfg = make_config(2, tagged Valid Location { x: 2, y: 1 }, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 2: tagged (2,1), ready");
            endaction

            // Slot 3: tagged to resource 2 at (2,2)
            action
                let cfg = make_config(3, tagged Valid Location { x: 2, y: 2 }, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 3: tagged (2,2), ready");
            endaction

            // Slot 4: untagged (goes to global stack)
            action
                let cfg = make_config(4, tagged Invalid, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 4: untagged, ready");
            endaction

            // Slot 5: untagged (goes to global stack, LIFO on top of slot 4)
            action
                let cfg = make_config(5, tagged Invalid, True);
                scheduler.write_config(cfg, True);
                $display("Programmed slot 5: untagged, ready");
            endaction

            $display("");
            $display("--- Starting scheduler at cycle %0d ---", cycle_count);
            scheduler.start();

            $display("--- Waiting for scheduling to complete ---");
            $display("Expected: global (more recent) instructions scheduled first,");
            $display("          then tagged instructions on designated resources.");
            $display("          No head-of-line blocking across different resources.");
            $display("");

            repeat(200) noAction;

            $display("");
            $display("--- Checking is_finished ---");
            if (scheduler.is_finished)
                $display("PASS: Scheduler reports finished");
            else
                $display("INFO: Scheduler not yet finished (may need more cycles)");

            repeat(100) noAction;

            action
                if (scheduler.is_finished) begin
                    $display("PASS: All instructions scheduled successfully");
                    test_success();
                end else begin
                    $display("FAIL: Scheduler did not finish in time");
                    test_failure();
                end
            endaction
        endseq
    );
endmodule
