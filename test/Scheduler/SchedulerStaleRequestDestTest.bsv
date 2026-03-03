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

typedef 1 NUM_TEST_RESOURCES;
typedef 10 NUM_TEST_SLOTS;

interface StaleTestHelper;
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
endinterface

module mkStaleTestHelper(StaleTestHelper);
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
        return 0;
    endmethod
endmodule

// Reproduces the stale request_dest bug:
//   1. Request forwarded for SID 0 → sets request_dest
//   2. SID 0 evicted (activity timeout) → request_dest NOT cleared (simulates direct Terminate bypassing scheduler)
//   3. New Request buffered for SID 0 → with fix, clears request_dest
//   4. Terminate arrives → should kill pending_request, NOT route to stale dest
(* synthesize *)
module mkSchedulerStaleRequestDestTest(Test);

    FIFOF#(GlobalPortID) unblock_token_in <- mkFIFOF;
    Vector#(NUM_TEST_RESOURCES, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Tag_Idle));
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) req_to_pt <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) sr_to_pt <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) invalidate_target <- replicateM(mkFIFOF);

    function ActionValue#(Bit#(NUM_PORTS)) m_configure(StaleTestHelper x, ReconfigurableMETA_CHAIN_3_Config y, Bit#(NUM_PORTS) blocked) = x.configure(y, blocked);
    Vector#(NUM_TEST_RESOURCES, StaleTestHelper) alloc_helpers <- replicateM(mkStaleTestHelper);

    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        unblock_token_in,
        activity_in,
        map(m_configure, alloc_helpers),
        request_from_ic,
        req_to_pt,
        sr_to_pt,
        invalidate_target,
        0,   // unit_base_offset
        1,   // num_resource_types
        1,   // num_x_resources_total
        1,   // num_x_for_this_type
        0,   // unit_y_offset
        ComputeType_MU
    );

    Reg#(UInt#(32)) cyc <- mkReg(0);
    rule count_cycles;
        cyc <= cyc + 1;
        if (cyc > 5000) begin
            $display("TIMEOUT at cycle %d", cyc);
            test_failure();
        end
    endrule

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_inv;
            invalidate_target[i].deq;
        endrule
    end

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_sr;
            sr_to_pt[i].deq;
        endrule
    end

    // Auto-drain req_to_pt for ports 1..NUM_PORTS-1 (port 0 is under test)
    for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_req;
            req_to_pt[i].deq;
        endrule
    end

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_MU };
    StreamID sid1 = StreamID { id: 1, compute_type: ComputeType_MU };

    Location loc_req = Location { x: 5, y: 2 };

    mkAutoFSM(seq
        $display("=== Stale request_dest test ===");

        // -- Configure: SID 0 ready, SID 1 not ready (1 resource) --
        action
            let c0 = createEmptyReconfigurableMETA_CHAIN_3_Config(sid0);
            c0.ready = True;
            scheduler.write_config(c0, True);
        endaction
        action
            let c1 = createEmptyReconfigurableMETA_CHAIN_3_Config(sid1);
            c1.ready = False;
            scheduler.write_config(c1, False);
        endaction
        scheduler.start();

        while (!scheduler.is_allocated(sid0)) noAction;
        $display("[%d] SID 0 allocated", cyc);

        // -- Phase 1: Forward a Request so request_dest[0][0] gets set --
        action
            request_from_ic.enq(tuple2(loc_req, tagged Tag_Request RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 0 },
                location: loc_req, ctr: 0
            }));
            $display("[%d] Sent Request ctr=0 for SID 0 port 0", cyc);
        endaction
        action
            req_to_pt[0].deq;
            $display("[%d] Drained forwarded Request", cyc);
        endaction

        // -- Phase 2: Push SID 1 to ready (via Request on port 1) --
        action
            request_from_ic.enq(tuple2(loc_req, tagged Tag_Request RequestType {
                request_id: GlobalPortID { sid: sid1, pid: 1 },
                location: loc_req, ctr: 0
            }));
            $display("[%d] Sent Request for SID 1 port 1 (makes SID 1 ready)", cyc);
        endaction

        // -- Phase 3: Wait for SID 0 activity decay → SID 1 allocated, SID 0 evicted --
        $display("[%d] Waiting for activity decay / eviction...", cyc);
        while (!scheduler.is_allocated(sid1)) noAction;
        $display("[%d] SID 1 allocated, SID 0 evicted", cyc);

        // At this point request_dest[0][0] still holds the stale CU location
        // from Phase 1 (no Terminate went through the scheduler to clear it).

        // -- Phase 4: Buffer a new Request for evicted SID 0 --
        // With the fix this also clears request_dest[0][0].
        action
            request_from_ic.enq(tuple2(loc_req, tagged Tag_Request RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 0 },
                location: loc_req, ctr: 1
            }));
            $display("[%d] Sent Request ctr=1 for SID 0 port 0 (should be buffered)", cyc);
        endaction

        // Give handle_request a cycle to process it
        noAction;

        // -- Phase 5: Send Terminate for the same (SID 0, port 0, ctr=1) --
        // BUG:  request_dest still valid → routed to stale dest → forwarded on req_to_pt[0]
        // FIX:  request_dest was cleared in Phase 4 → kills pending_request → consumed silently
        action
            request_from_ic.enq(tuple2(loc_req, tagged Tag_Terminate RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 0 },
                location: loc_req, ctr: 1
            }));
            $display("[%d] Sent Terminate ctr=1 for SID 0 port 0", cyc);
        endaction

        // Let it settle
        repeat(5) noAction;

        // -- Phase 6: Verify --
        action
            if (req_to_pt[0].notEmpty) begin
                $display("[%d] FAIL: Terminate was forwarded to stale dest instead of killing pending_request", cyc);
                $display("  Stale message: ", fshow(req_to_pt[0].first));
                test_failure();
            end else begin
                $display("[%d] PASS: Terminate correctly killed pending_request", cyc);
            end
        endaction

        $display("=== Stale request_dest test PASSED ===");
        test_success();
    endseq);
endmodule
