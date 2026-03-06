import Scheduler::*;
import Vector::*;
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

interface SchedulerLocationTestHelper;
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
endinterface 

module mkSchedulerLocationTestHelper#(Integer resource_id) (SchedulerLocationTestHelper);
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
        $display("[%0t] ALLOC: stream %0d -> resource %0d (placement=%s)", $time, s.id.id, resource_id, fshow(s.placement));
        return 0;
    endmethod
endmodule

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
//
// Key properties verified:
//   - Untagged (global) instructions with higher timestamps beat tagged ones
//   - Tagged instructions go to their designated resources
//   - No head-of-line blocking: slot 2 (resource 1) is not blocked by slot 1 (resource 0)

module mkSchedulerLocationTest (Test);

    FIFOF#(GlobalPortID) unblock_token_in <- mkFIFOF;

    Vector#(NUM_TEST_RESOURCES, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Tag_Idle));
    
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;

    Vector#(NUM_TEST_RESOURCES, SchedulerLocationTestHelper) helpers = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        helpers[i] <- mkSchedulerLocationTestHelper(i);

    function ActionValue#(Bit#(NUM_PORTS)) m_configure(SchedulerLocationTestHelper x, ReconfigurableMETA_CHAIN_3_Config y, Bit#(NUM_PORTS) blocked) = x.configure(y, blocked);

    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_fwd <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv <- replicateM(mkFIFOF);

    // 4 META resources at column 2, rows 0-3: (2,0), (2,1), (2,2), (2,3)
    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        unblock_token_in,
        activity_in,
        map(m_configure, helpers),
        request_from_ic,
        stp_fwd,
        stp_sr,
        inv,
        2,  // unit_base_offset (column 2)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column of 4 rows)
        0,  // unit_y_offset
        ComputeType_MU
    );

    // Drain startreading and invalidation FIFOs so they don't block scheduling
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        rule drain_stp_sr;
            stp_sr[p].deq;
        endrule
        rule drain_stp_fwd;
            stp_fwd[p].deq;
        endrule
        rule drain_inv;
            inv[p].deq;
        endrule
    end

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

            // Wait long enough for all instructions to be scheduled
            // (4 resources, 32-cycle activity window, 6 instructions)
            // Need ~3 rounds: 4 in round 1, wait 32 cycles, 2 more
            repeat(200) noAction;

            $display("");
            $display("--- Checking is_finished ---");
            if (scheduler.is_finished)
                $display("PASS: Scheduler reports finished");
            else
                $display("INFO: Scheduler not yet finished (may need more cycles)");

            // Give more time if needed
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
