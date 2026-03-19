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

typedef 4 NUM_RESOURCES;
typedef 10 NUM_SLOTS;

(* synthesize *)
module mkSchedulerRequestRoutingTest(Test);

    Scheduler#(NUM_RESOURCES, NUM_SLOTS, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        vec(tuple2(0, 0), tuple2(0, 1), tuple2(0, 2), tuple2(0, 3)),
        ComputeType_MU
    );

    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule count_cycles;
        cycle <= cycle + 1;
        if (cycle > 5000) begin
            $display("TIMEOUT at cycle %d", cycle);
            test_failure();
        end
    endrule

    // Drain allocation, invalidation, and startreading FIFOs
    for (Integer i = 0; i < valueOf(NUM_RESOURCES); i = i + 1) begin
        rule drain_alloc;
            scheduler.requests_to_allocate_fifos[i].deq;
        endrule
    end
    rule drain_invalidate;
        scheduler.invalidate_target_fifo.deq;
    endrule
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_startreading;
            scheduler.startreading_to_preemption_table_fifos[i].deq;
        endrule
    end

    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_MU };
    StreamID sid1 = StreamID { id: 1, compute_type: ComputeType_MU };

    Location loc_requestor = Location { x: 5, y: 2 };

    mkAutoFSM(seq
        $display("=== Test 1: Request routed to allocated target ===");
        action
            let c = createEmptyReconfigurableMETA_CHAIN_3_Config(sid0);
            c.ready = True;
            scheduler.write_config(c, True);
        endaction
        action
            let c = createEmptyReconfigurableMETA_CHAIN_3_Config(sid1);
            c.ready = True;
            scheduler.write_config(c, True);
        endaction
        scheduler.start();

        // Wait for SID 0 to be allocated
        while (!scheduler.is_allocated(sid0)) noAction;
        $display("SID 0 allocated at cycle %d", cycle);

        // Send a Request for SID 0, port 0
        action
            let rq = RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 0 },
                location: loc_requestor,
                ctr: 0
            };
            scheduler.request_from_ic_fifo.enq(tuple2(loc_requestor, tagged Tag_Request rq));
            $display("Enqueued Request for SID 0 port 0");
        endaction

        // Should appear on requests_to_preemption_table_fifos[0] with valid destination
        action
            let msg = scheduler.requests_to_preemption_table_fifos[0].first;
            scheduler.requests_to_preemption_table_fifos[0].deq;
            $display("Got forwarded request: ", fshow(msg));
            if (msg.stp matches tagged Tag_Request .r) begin
                $display("PASS: Request forwarded to (%d, %d)", msg.dest_x, msg.dest_y);
            end else begin
                $display("FAIL: Expected Tag_Request, got: ", fshow(msg.stp));
                test_failure();
            end
        endaction

        $display("=== Test 2: Terminate routed to stored destination ===");
        // Send a Terminate for the same (SID 0, port 0)
        action
            let rq = RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 0 },
                location: loc_requestor,
                ctr: 0
            };
            scheduler.request_from_ic_fifo.enq(tuple2(loc_requestor, tagged Tag_Terminate rq));
            $display("Enqueued Terminate for SID 0 port 0");
        endaction

        action
            let msg = scheduler.requests_to_preemption_table_fifos[0].first;
            scheduler.requests_to_preemption_table_fifos[0].deq;
            $display("Got forwarded terminate: ", fshow(msg));
            if (msg.stp matches tagged Tag_Terminate .r) begin
                $display("PASS: Terminate forwarded to (%d, %d)", msg.dest_x, msg.dest_y);
            end else begin
                $display("FAIL: Expected Tag_Terminate, got: ", fshow(msg.stp));
                test_failure();
            end
        endaction

        $display("=== Test 3: Verify both SIDs allocated ===");
        while (!scheduler.is_allocated(sid1)) noAction;
        $display("SID 1 allocated at cycle %d", cycle);

        $display("=== Test 4: Terminate kills pending request (no routing entry) ===");
        action
            let rq = RequestType {
                request_id: GlobalPortID { sid: sid0, pid: 1 },
                location: loc_requestor,
                ctr: 0
            };
            scheduler.request_from_ic_fifo.enq(tuple2(loc_requestor, tagged Tag_Terminate rq));
            $display("Enqueued Terminate for SID 0 port 1 (never requested)");
        endaction
        repeat(5) noAction;

        action
            if (scheduler.requests_to_preemption_table_fifos[1].notEmpty) begin
                $display("FAIL: Terminate for unrequested (SID,port) should not be forwarded");
                test_failure();
            end else begin
                $display("PASS: Terminate for unrequested (SID,port) silently consumed");
            end
        endaction

        $display("=== All scheduler request routing tests passed ===");
        test_success();
    endseq);
endmodule
