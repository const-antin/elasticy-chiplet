import Scheduler::*;
import SchedulerReadyFIFOs::*;
import AllocationTracker::*;
import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import Configs::*;
import GetPut::*;
import StmtFSM::*;
import FShow::*;
import TestBase::*;
import ConfigReg::*;

typedef 2 NUM_TEST_RESOURCES;
typedef 4 NUM_TEST_SLOTS;

typedef struct {
    StreamID id;
    Maybe#(Location) placement;
    UInt#(8) payload;
} TestConfig deriving (Bits, FShow, Eq);

instance HasStreamID#(TestConfig);
    function StreamID getStreamID(TestConfig x) = x.id;
endinstance

instance HasPlacement#(TestConfig);
    function Maybe#(Location) getPlacement(TestConfig x) = x.placement;
endinstance

function StreamID mkSID(UInt#(16) i);
    return StreamID { id: i, compute_type: ComputeType_MU };
endfunction

function GlobalPortID mkGPID(UInt#(16) sid_id, PortID pid);
    return GlobalPortID { sid: mkSID(sid_id), pid: pid };
endfunction

function RequestChannel mkTagRequest(UInt#(16) sid_id, PortID pid, XLoc lx, YLoc ly);
    return tagged Tag_Request RequestType {
        request_id: mkGPID(sid_id, pid),
        location: Location { x: lx, y: ly },
        ctr: 0
    };
endfunction

function TestConfig mkTestCfg(UInt#(16) sid_id, XLoc px, YLoc py, UInt#(8) val);
    return TestConfig {
        id: mkSID(sid_id),
        placement: tagged Valid Location { x: px, y: py },
        payload: val
    };
endfunction

// ============================================================
// Test 1: Basic config write, start, scheduling, and done
// ============================================================
(* synthesize *)
module mkSchedulerBasicTest (Test);

    Vector#(NUM_TEST_RESOURCES, FIFOF#(Bool)) done_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_TEST_RESOURCES, Reg#(Maybe#(TestConfig))) captured_config
        <- replicateM(mkReg(tagged Invalid));

    function Action do_reconf(Integer i, TestConfig cfg);
        return action
            captured_config[i] <= tagged Valid cfg;
        endaction;
    endfunction

    Vector#(NUM_TEST_RESOURCES, function Action f(TestConfig s)) reconf_vec = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        reconf_vec[i] = do_reconf(i);

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    FIFOF#(DataWithTarget) fabric_out <- mkSizedFIFOF(16);
    FIFOF#(GlobalPortID) invalidate_target <- mkSizedFIFOF(8);

    Vector#(NUM_TEST_RESOURCES, Tuple2#(XLoc, YLoc)) coords = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        coords[i] = tuple2(fromInteger(i), 0);

    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, TestConfig) sched <- mkScheduler(
        done_fifos, reconf_vec, request_from_ic, fabric_out, invalidate_target, coords, ComputeType_MU
    );

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    rule tick;
        cycle_ctr <= cycle_ctr + 1;
        if (cycle_ctr > 10000) begin
            $display("FAIL: timeout at cycle %0d", cycle_ctr);
            test_failure();
        end
    endrule

    rule drain_fabric if (fabric_out.notEmpty);
        let d = fabric_out.first;
        fabric_out.deq;
        $display("[CC %0d] fabric_out: x=%0d y=%0d", cycle_ctr, d.x, d.y);
    endrule

    rule drain_inv if (invalidate_target.notEmpty);
        invalidate_target.deq;
    endrule

    mkAutoFSM(seq
        $display("=== Scheduler Basic Test ===");

        sched.write_config(mkTestCfg(0, 0, 0, 42), True);
        sched.write_config(mkTestCfg(1, 1, 0, 99), True);
        $display("[CC %0d] Wrote 2 configs", cycle_ctr);

        sched.start();
        $display("[CC %0d] Scheduler started", cycle_ctr);

        repeat(10) noAction;

        action
            Bool found0 = False;
            Bool found1 = False;
            for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1) begin
                if (captured_config[i] matches tagged Valid .c) begin
                    if (c.id == mkSID(0)) found0 = True;
                    if (c.id == mkSID(1)) found1 = True;
                end
            end
            if (!found0) begin $display("FAIL: cfg0 not dispatched"); test_failure(); end
            if (!found1) begin $display("FAIL: cfg1 not dispatched"); test_failure(); end
            $display("[CC %0d] Both configs dispatched correctly", cycle_ctr);
        endaction

        action
            if (sched.is_finished) begin
                $display("FAIL: scheduler reports finished while resources busy");
                test_failure();
            end
        endaction

        done_fifos[0].enq(True);
        repeat(5) noAction;

        action
            if (sched.is_finished) begin
                $display("FAIL: scheduler should not be finished yet");
                test_failure();
            end
        endaction

        done_fifos[1].enq(True);
        repeat(5) noAction;

        action
            if (!sched.is_finished) begin
                $display("FAIL: scheduler should be finished");
                test_failure();
            end
            $display("[CC %0d] Scheduler correctly reports finished", cycle_ctr);
        endaction

        $display("=== Scheduler Basic Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================
// Test 2: Request handling — unallocated node buffers request,
//         then flushes to fabric after scheduling
// ============================================================
(* synthesize *)
module mkSchedulerRequestTest (Test);

    Vector#(NUM_TEST_RESOURCES, FIFOF#(Bool)) done_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_TEST_RESOURCES, Reg#(Maybe#(TestConfig))) captured_config
        <- replicateM(mkReg(tagged Invalid));

    function Action do_reconf(Integer i, TestConfig cfg);
        return action
            captured_config[i] <= tagged Valid cfg;
        endaction;
    endfunction

    Vector#(NUM_TEST_RESOURCES, function Action f(TestConfig s)) reconf_vec = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        reconf_vec[i] = do_reconf(i);

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    FIFOF#(DataWithTarget) fabric_out <- mkSizedFIFOF(16);
    FIFOF#(GlobalPortID) invalidate_target <- mkSizedFIFOF(8);

    Vector#(NUM_TEST_RESOURCES, Tuple2#(XLoc, YLoc)) coords = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        coords[i] = tuple2(fromInteger(i), 0);

    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, TestConfig) sched <- mkScheduler(
        done_fifos, reconf_vec, request_from_ic, fabric_out, invalidate_target, coords, ComputeType_MU
    );

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    rule tick;
        cycle_ctr <= cycle_ctr + 1;
        if (cycle_ctr > 10000) begin
            $display("FAIL: timeout at cycle %0d", cycle_ctr);
            test_failure();
        end
    endrule

    FIFOF#(DataWithTarget) captured_fabric <- mkSizedFIFOF(32);
    rule capture_fabric if (fabric_out.notEmpty);
        let d = fabric_out.first;
        fabric_out.deq;
        captured_fabric.enq(d);
        $display("[CC %0d] fabric_out captured: x=%0d y=%0d", cycle_ctr, d.x, d.y);
    endrule

    rule drain_inv if (invalidate_target.notEmpty);
        invalidate_target.deq;
    endrule

    mkAutoFSM(seq
        $display("=== Scheduler Request Test ===");

        // Config NOT ready — scheduler won't schedule until a request arrives
        sched.write_config(mkTestCfg(0, 0, 0, 1), False);
        sched.start();
        $display("[CC %0d] Started with non-ready config", cycle_ctr);

        repeat(5) noAction;

        // Verify nothing gets scheduled when there are no requests
        action
            if (captured_config[0] matches tagged Valid .c) begin
                $display("FAIL: config dispatched before any request");
                test_failure();
            end
            $display("[CC %0d] Correctly no dispatch without request", cycle_ctr);
        endaction

        // Inject request for SID 0 port 0 — triggers scheduling
        action
            request_from_ic.enq(tuple2(Location { x: 5, y: 5 }, mkTagRequest(0, 0, 5, 5)));
            $display("[CC %0d] Injected request for SID 0 port 0", cycle_ctr);
        endaction

        repeat(15) noAction;

        // Request should have triggered scheduling + flush
        action
            if (captured_config[0] matches tagged Valid .c)
                $display("[CC %0d] Config dispatched after request (SID %0d)", cycle_ctr, c.id.id);
            else begin
                $display("FAIL: config not dispatched after request");
                test_failure();
            end
        endaction

        // The flushed request should target resource 0's coords (0,0)
        action
            if (!captured_fabric.notEmpty) begin
                $display("FAIL: expected flushed request for port 0");
                test_failure();
            end
            let d = captured_fabric.first;
            captured_fabric.deq;
            if (d.x != 0 || d.y != 0) begin
                $display("FAIL: expected coords (0,0) got (%0d,%0d)", d.x, d.y);
                test_failure();
            end
            $display("[CC %0d] Port 0 request correctly flushed to (0,0)", cycle_ctr);
        endaction

        // Inject second request for SID 0 port 1 — node now allocated, should forward immediately
        action
            request_from_ic.enq(tuple2(Location { x: 5, y: 5 }, mkTagRequest(0, 1, 5, 5)));
            $display("[CC %0d] Injected request for SID 0 port 1", cycle_ctr);
        endaction

        repeat(5) noAction;

        action
            if (!captured_fabric.notEmpty) begin
                $display("FAIL: expected immediate forward for port 1");
                test_failure();
            end
            let d = captured_fabric.first;
            captured_fabric.deq;
            if (d.x != 0 || d.y != 0) begin
                $display("FAIL: expected coords (0,0) got (%0d,%0d)", d.x, d.y);
                test_failure();
            end
            $display("[CC %0d] Port 1 request correctly forwarded to (0,0)", cycle_ctr);
        endaction

        $display("=== Scheduler Request Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================
// Test 3: Allocated node — request forwarded immediately
// ============================================================
(* synthesize *)
module mkSchedulerAllocatedRequestTest (Test);

    Vector#(NUM_TEST_RESOURCES, FIFOF#(Bool)) done_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_TEST_RESOURCES, Reg#(Maybe#(TestConfig))) captured_config
        <- replicateM(mkReg(tagged Invalid));

    function Action do_reconf(Integer i, TestConfig cfg);
        return action
            captured_config[i] <= tagged Valid cfg;
        endaction;
    endfunction

    Vector#(NUM_TEST_RESOURCES, function Action f(TestConfig s)) reconf_vec = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        reconf_vec[i] = do_reconf(i);

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    FIFOF#(DataWithTarget) fabric_out <- mkSizedFIFOF(16);
    FIFOF#(GlobalPortID) invalidate_target <- mkSizedFIFOF(8);

    Vector#(NUM_TEST_RESOURCES, Tuple2#(XLoc, YLoc)) coords = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        coords[i] = tuple2(fromInteger(i), 0);

    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, TestConfig) sched <- mkScheduler(
        done_fifos, reconf_vec, request_from_ic, fabric_out, invalidate_target, coords, ComputeType_MU
    );

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    rule tick;
        cycle_ctr <= cycle_ctr + 1;
        if (cycle_ctr > 10000) begin
            $display("FAIL: timeout at cycle %0d", cycle_ctr);
            test_failure();
        end
    endrule

    FIFOF#(DataWithTarget) captured_fabric <- mkSizedFIFOF(32);
    rule capture_fabric if (fabric_out.notEmpty);
        let d = fabric_out.first;
        fabric_out.deq;
        captured_fabric.enq(d);
        $display("[CC %0d] fabric_out: x=%0d y=%0d", cycle_ctr, d.x, d.y);
    endrule

    rule drain_inv if (invalidate_target.notEmpty);
        invalidate_target.deq;
    endrule

    mkAutoFSM(seq
        $display("=== Scheduler Allocated Request Test ===");

        sched.write_config(mkTestCfg(0, 0, 0, 42), True);
        sched.start();

        repeat(15) noAction;

        action
            if (captured_config[0] matches tagged Valid .c)
                $display("[CC %0d] Config dispatched to resource 0", cycle_ctr);
            else begin
                $display("FAIL: config not dispatched after 15 cycles");
                test_failure();
            end
        endaction

        // Request for allocated node — should go directly to fabric_out
        action
            request_from_ic.enq(tuple2(Location { x: 3, y: 3 }, mkTagRequest(0, 0, 3, 3)));
            $display("[CC %0d] Injected request for allocated SID 0", cycle_ctr);
        endaction

        repeat(5) noAction;

        action
            if (!captured_fabric.notEmpty) begin
                $display("FAIL: fabric_out should have the forwarded request");
                test_failure();
            end
            let d = captured_fabric.first;
            captured_fabric.deq;
            if (d.x != 0 || d.y != 0) begin
                $display("FAIL: expected coords (0,0) got (%0d,%0d)", d.x, d.y);
                test_failure();
            end
            $display("[CC %0d] Immediate forward correct", cycle_ctr);
        endaction

        $display("=== Scheduler Allocated Request Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================
// Test 4: Done + reschedule on single resource
// ============================================================
(* synthesize *)
module mkSchedulerRescheduleTest (Test);

    Vector#(NUM_TEST_RESOURCES, FIFOF#(Bool)) done_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_TEST_RESOURCES, Reg#(Maybe#(TestConfig))) captured_config
        <- replicateM(mkReg(tagged Invalid));

    function Action do_reconf(Integer i, TestConfig cfg);
        return action
            captured_config[i] <= tagged Valid cfg;
            $display("  reconf[%0d] called with SID %0d", i, cfg.id.id);
        endaction;
    endfunction

    Vector#(NUM_TEST_RESOURCES, function Action f(TestConfig s)) reconf_vec = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        reconf_vec[i] = do_reconf(i);

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    FIFOF#(DataWithTarget) fabric_out <- mkSizedFIFOF(16);
    FIFOF#(GlobalPortID) invalidate_target <- mkSizedFIFOF(8);

    // Only 1 resource — forces sequential scheduling
    Vector#(1, Tuple2#(XLoc, YLoc)) coords1 = newVector;
    coords1[0] = tuple2(0, 0);

    Vector#(1, FIFOF#(Bool)) done1 = newVector;
    done1[0] = done_fifos[0];

    Vector#(1, function Action f(TestConfig s)) reconf1 = newVector;
    reconf1[0] = reconf_vec[0];

    Scheduler#(1, NUM_TEST_SLOTS, TestConfig) sched <- mkScheduler(
        done1, reconf1, request_from_ic, fabric_out, invalidate_target, coords1, ComputeType_MU
    );

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    rule tick;
        cycle_ctr <= cycle_ctr + 1;
        if (cycle_ctr > 10000) begin
            $display("FAIL: timeout at cycle %0d", cycle_ctr);
            test_failure();
        end
    endrule

    rule drain_fabric if (fabric_out.notEmpty); fabric_out.deq; endrule
    rule drain_inv if (invalidate_target.notEmpty); invalidate_target.deq; endrule

    mkAutoFSM(seq
        $display("=== Scheduler Reschedule Test ===");

        sched.write_config(mkTestCfg(0, 0, 0, 1), True);
        sched.write_config(mkTestCfg(1, 0, 0, 2), True);
        sched.start();
        $display("[CC %0d] Started with 2 ready configs on 1 resource", cycle_ctr);

        repeat(15) noAction;

        action
            if (captured_config[0] matches tagged Valid .c)
                $display("[CC %0d] First dispatch: SID %0d", cycle_ctr, c.id.id);
            else begin
                $display("FAIL: no dispatch happened");
                test_failure();
            end
        endaction

        captured_config[0] <= tagged Invalid;
        done_fifos[0].enq(True);
        $display("[CC %0d] Sent done for resource 0", cycle_ctr);

        repeat(15) noAction;

        action
            if (captured_config[0] matches tagged Valid .c)
                $display("[CC %0d] Second dispatch: SID %0d", cycle_ctr, c.id.id);
            else begin
                $display("FAIL: second config not dispatched after done");
                test_failure();
            end
        endaction

        done_fifos[0].enq(True);
        repeat(10) noAction;

        action
            if (!sched.is_finished) begin
                $display("FAIL: scheduler should be finished");
                test_failure();
            end
            $display("[CC %0d] Scheduler correctly finished", cycle_ctr);
        endaction

        $display("=== Scheduler Reschedule Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================
// Test 5: Compute type filter — wrong type request stays in FIFO
// ============================================================
(* synthesize *)
module mkSchedulerComputeTypeFilterTest (Test);

    Vector#(NUM_TEST_RESOURCES, FIFOF#(Bool)) done_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_TEST_RESOURCES, Reg#(Maybe#(TestConfig))) captured_config
        <- replicateM(mkReg(tagged Invalid));

    function Action do_reconf(Integer i, TestConfig cfg);
        return action
            captured_config[i] <= tagged Valid cfg;
        endaction;
    endfunction

    Vector#(NUM_TEST_RESOURCES, function Action f(TestConfig s)) reconf_vec = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        reconf_vec[i] = do_reconf(i);

    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    FIFOF#(DataWithTarget) fabric_out <- mkSizedFIFOF(16);
    FIFOF#(GlobalPortID) invalidate_target <- mkSizedFIFOF(8);

    Vector#(NUM_TEST_RESOURCES, Tuple2#(XLoc, YLoc)) coords = newVector;
    for (Integer i = 0; i < valueOf(NUM_TEST_RESOURCES); i = i + 1)
        coords[i] = tuple2(fromInteger(i), 0);

    Scheduler#(NUM_TEST_RESOURCES, NUM_TEST_SLOTS, TestConfig) sched <- mkScheduler(
        done_fifos, reconf_vec, request_from_ic, fabric_out, invalidate_target, coords, ComputeType_MU
    );

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    rule tick;
        cycle_ctr <= cycle_ctr + 1;
        if (cycle_ctr > 10000) begin
            $display("FAIL: timeout at cycle %0d", cycle_ctr);
            test_failure();
        end
    endrule

    rule drain_fabric if (fabric_out.notEmpty); fabric_out.deq; endrule
    rule drain_inv if (invalidate_target.notEmpty); invalidate_target.deq; endrule

    mkAutoFSM(seq
        $display("=== Scheduler ComputeType Filter Test ===");

        sched.start();

        action
            let wrong_gpid = GlobalPortID {
                sid: StreamID { id: 0, compute_type: ComputeType_IO },
                pid: 0
            };
            RequestChannel rq = tagged Tag_Request RequestType {
                request_id: wrong_gpid,
                location: Location { x: 0, y: 0 },
                ctr: 0
            };
            request_from_ic.enq(tuple2(Location { x: 0, y: 0 }, rq));
            $display("[CC %0d] Injected wrong-type request (IO)", cycle_ctr);
        endaction

        repeat(10) noAction;

        action
            if (!request_from_ic.notEmpty) begin
                $display("FAIL: MU scheduler should not consume IO request");
                test_failure();
            end
            $display("[CC %0d] Correctly ignored non-MU request", cycle_ctr);
        endaction

        request_from_ic.deq;

        $display("=== Scheduler ComputeType Filter Test PASSED ===");
        test_success();
    endseq);
endmodule
