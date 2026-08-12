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
import Reconfigurable_IO_3META::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import CommitIfc::*;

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
        sched.write_config(cfg_not_mine, True);
        sched.write_config(cfg_mine, False);
        sched.start();
        sched.put_request(tagged Tag_Request rq0);
        await(saw_config_ready);
        await(sched.delivery_port() matches tagged Valid .p ? p == 2 : False);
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

    // ReconfigurableIO_3META's offchip credit grant methods are
    // (* always_enabled *), so some rule must drive them unconditionally
    // every cycle (matching the pattern used by other tests that instantiate
    // this interface, e.g. test/Interconnect/IOtoICThroughputTest.bsv).
    rule always_grant;
        grp.offchip_read_credit_grant(False);
        grp.offchip_write_credit_grant(False);
    endrule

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
        //
        // A single bare datain() call (rather than a retry loop that
        // re-drives every cycle until reconfig_applied) turns out to be the
        // right choice here, not just an optional simplification: the
        // embedded scheduler's own handle_request rule is declared more
        // urgent than schedule_execute (see Scheduler.bsv's
        // descending_urgency pragma), so a loop that keeps redelivering the
        // same request every cycle keeps handle_request continuously
        // re-triggered and starves schedule_execute forever -- the config
        // never gets dispatched and reconfig_applied never fires. One
        // delivery lets the scheduler's request-then-dispatch pipeline
        // (handle_request -> schedule_execute -> flush_pending_requests)
        // actually drain.
        //
        // This single-cycle datain() call also assumes there is no
        // competing traffic on port 0 the same cycle it fires -- with
        // nothing else driving grp.recvs[0] in this test, that always holds
        // here, but it's a load-bearing assumption: a test that later adds
        // concurrent port-0 traffic around this step would need to either
        // sequence around it or re-check that the request still lands.
        grp.recvs[0].datain(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq0.location, ctr: rq0.ctr,
                requester_port: rq0.requester_port, target_location: rq0.target_location },
            id: rq0.request_id }));
        await(saw_reconfig);
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            Bool matches_rq0 = (resp matches tagged Tag_Response .r ? r.request.request_id == rq0.request_id : False);
            if (!matches_rq0)
                test_failure_with_code(3);
        endaction
        test_success();
    endseq);
endmodule

// Regression/liveness check for the consume_delivery starvation fix: a
// scheduler hand-off pending for port 0 must flush within a small, bounded
// number of cycles even while a *different* port (port 1) has sustained,
// unrelated plain-data fabric traffic of its own.
//
// This test's design changed twice while chasing a genuine dynamic
// discriminator for the underlying bug; both dead ends are worth recording
// so nobody re-treads them:
//
//  1. The bug (see the fix report's "Important" finding) was that
//     consume_delivery's dispatch loop touched every handshake_input_fifos[i]
//     (guarded per-iteration, but bsc's static conflict analysis can't see
//     that only the matching i fires at runtime), so it conflicted with --
//     and was starved by -- every port's merge_port_input, not just the
//     delivery's own target. The first fix kept consume_delivery as a
//     single rule dynamically selecting the target port, and added
//     descending_urgency pragmas forcing it to beat every merge_port_input
//     instance.
//  2. That single-rule fix harbored a second, independent bug, found while
//     trying to make *this* test actually discriminate the first fix: bsc
//     compiles a dynamically-indexed conditional call to an
//     implicitly-guarded action method (handshake_input_fifos[i].enq(),
//     selected via a runtime port index) to a condition requiring *every*
//     possible index's guard (notFull) to hold, not just the selected one's
//     -- confirmed directly via the generated .sched file, and reproduced
//     identically whether the dynamic selection was written as a `for` loop
//     or a `case`. Any single successful noise write to a *different* port's
//     handshake_input_fifos (which, once written, never drains -- nothing
//     dequeues data addressed to a StreamID this group never configured)
//     would therefore permanently block consume_delivery altogether,
//     independent of the priority pragmas. The real fix was structural:
//     Reconfigurable_IO_3META.bsv now has one consume_delivery rule *per
//     statically-known port index*, exactly mirroring merge_port_input's own
//     per-port structure. Each generated rule only ever references its own
//     fixed handshake_input_fifos[i], so there is no dynamic index for bsc
//     to mishandle, and -- as a direct consequence -- a per-port
//     consume_delivery_i no longer conflicts with any *other* port's
//     merge_port_input at all: the cross-port scenario this test exercises
//     can no longer be starved by construction, independent of the
//     descending_urgency pragmas. Confirmed via the generated .sched file:
//     every consume_delivery_i now shows "Blocking rules: (none)".
//
// Given (2), this test can no longer serve as a dynamic negative control for
// the descending_urgency pragmas specifically (disabling them changes
// nothing observable here anymore -- the structural per-port split alone
// prevents the starvation this test drives at). Attempting to build a
// same-port dynamic discriminator for the pragmas instead (noise on port 0,
// racing consume_delivery for port 0) does not work either: any successful
// noise write into a port's single-slot handshake_input_fifos[i] pipeline
// FIFO permanently fills it (again, nothing ever drains unmatched data), so
// whichever of {consume_delivery_i, merge_port_input_i} happens to *arrive
// first* while the FIFO is still empty wins outright, regardless of rule
// priority -- that tests arrival order, not priority. The descending_urgency
// pragmas' remaining scope (tie-breaking when both are simultaneously ready
// to write the *same* still-empty slot in the *same* cycle) is a genuine
// hardware-scheduling property, not something a bounded Bluesim run can
// reliably force or observe. The .sched file's "Blocking rules" listing --
// the same method used to find the original bug -- remains the authoritative
// verification for the pragmas; see the fix report.
//
// What this test still usefully proves: the whole detect_delivery /
// consume_delivery_i / merge_port_input mechanism works correctly, with no
// regression and no self-deadlock, when a completely unrelated port is under
// sustained load -- a real liveness property, just not a proof of the
// priority pragmas specifically.
module mkGroupSchedulerNoStarvationTest (Test);
    Location loc = Location { x: 4, y: 4 };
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

    // Dummy data payload for the noise message, driven on port 1 -- a
    // different port from the one the delivery targets (port 0). Its
    // content is irrelevant (this group never configures the noise
    // StreamID, so nothing downstream ever inspects it); what matters is
    // that it is NOT Tag_Request/Tag_Terminate, so merge_port_input_1
    // always takes its plain-passthrough branch and keeps trying to fire
    // every cycle, independent of the embedded scheduler's own state.
    StreamID sid_noise = StreamID { id: 9, compute_type: ComputeType_IO };
    ChannelMessage noise_msg = ChannelMessage {
        body: tagged Tag_Data tuple4(tagged Tag_Scalar 0, 0, 0, 0),
        id: GlobalPortID { sid: sid_noise, pid: 1 } };

    rule always_grant;
        grp.offchip_read_credit_grant(False);
        grp.offchip_write_credit_grant(False);
    endrule

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    // Only start hammering port 1 once reconfiguration has landed, so the
    // noise is concurrent with the actual delivery-flush window this test
    // targets (the cycles between the scheduler flushing sid0's pending
    // request and consume_delivery draining it into port 0's handshake),
    // rather than with the unrelated initial request hand-off.
    Reg#(Bool) spam_active <- mkReg(False);
    rule activate_spam if (saw_reconfig);
        spam_active <= True;
    endrule

    rule spam_port1 if (spam_active);
        grp.recvs[1].datain(pack(noise_msg));
    endrule

    // Watchdog: 200 cycles is generous headroom over the handful of cycles
    // the delivery took in mkGroupSchedulerSmokeTest with no competing
    // traffic at all.
    Reg#(UInt#(16)) cc <- mkReg(0);
    rule count_cycles;
        cc <= cc + 1;
    endrule
    rule watchdog if (cc > 200 && !grp.get_port_responses[0].has_port_response());
        test_failure_with_code(5); // starved: delivery to port 0 never completed
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        grp.recvs[0].datain(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq0.location, ctr: rq0.ctr,
                requester_port: rq0.requester_port, target_location: rq0.target_location },
            id: rq0.request_id }));
        await(saw_reconfig);
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            Bool matches_rq0 = (resp matches tagged Tag_Response .r ? r.request.request_id == rq0.request_id : False);
            if (!matches_rq0)
                test_failure_with_code(6);
        endaction
        test_success();
    endseq);
endmodule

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
        // A single datain() call, not a retry loop -- see
        // mkGroupSchedulerSmokeTest above for why: the embedded scheduler's
        // handle_request rule is more urgent than schedule_execute, so
        // continuously redelivering the same request every cycle keeps
        // handle_request re-triggered and starves schedule_execute (and
        // thus reconfig_applied) forever.
        grp.recvs[0].datain(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq0.location, ctr: rq0.ctr,
                requester_port: rq0.requester_port, target_location: rq0.target_location },
            id: rq0.request_id }));
        await(saw_reconfig);
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            Bool matches_rq0 = (resp matches tagged Tag_Response .r ? r.request.request_id == rq0.request_id : False);
            if (!matches_rq0)
                test_failure_with_code(5);
        endaction
        test_success();
    endseq);
endmodule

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
        // A single datain() call, not a retry loop -- see
        // mkGroupSchedulerSmokeTest above for why: the embedded scheduler's
        // handle_request rule is more urgent than schedule_execute, so
        // continuously redelivering the same request every cycle keeps
        // handle_request re-triggered and starves schedule_execute (and
        // thus reconfig_applied) forever.
        grp.recvs[0].datain(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq0.location, ctr: rq0.ctr,
                requester_port: rq0.requester_port, target_location: rq0.target_location },
            id: rq0.request_id }));
        await(saw_reconfig);
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            Bool matches_rq0 = (resp matches tagged Tag_Response .r ? r.request.request_id == rq0.request_id : False);
            if (!matches_rq0)
                test_failure_with_code(4);
        endaction
        test_success();
    endseq);
endmodule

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

    // ReconfigurablePMU_3META_COMPUTE's offchip credit grant methods are
    // (* always_enabled *), so some rule must drive them unconditionally
    // every cycle (matching the pattern used by mkGroupSchedulerSmokeTest
    // for ReconfigurableIO_3META above).
    rule always_grant;
        grp.offchip_read_credit_grant(False);
        grp.offchip_write_credit_grant(False);
    endrule

    Reg#(Bool) saw_reconfig <- mkReg(False);
    rule watch_reconfig;
        if (grp.reconfig_applied()) saw_reconfig <= True;
    endrule

    // Regression guard for a real deadlock found while building this test:
    // pmu1 (mkMemoryUnit) runs a multi-hundred-cycle boot-time table-init
    // state machine (init_v2p/init_ec in BSV_PMU.bsv -- TOTAL_VP_SPACE + SETS
    // cycles, ~640 here) that gates its own reconfigure() method's implicit
    // ready condition, but the embedded scheduler's config_ready()/
    // get_next_config() are only a one-shot pulse pair (Scheduler.bsv). A
    // rule gated directly on scheduler.config_ready() (as the other three
    // group files' apply_scheduler_config is) would have its implicit guard
    // false at the exact cycle the pulse fires here -- the first request in
    // this test lands within ~20 cycles, long before pmu1's init completes
    // -- silently losing the dispatched config forever and hanging Bluesim.
    // Reconfigurable_PMU_3META_COMPUTE.bsv fixes this by caching the pulse's
    // payload in pending_config (see its declaration there) so
    // apply_scheduler_config can wait as long as pmu1 needs. This watchdog
    // bounds the run so a regression of that fix fails fast (distinguishing
    // "never reconfigured" from "reconfigured but no response") instead of
    // hanging; 2000 cycles is generous headroom over the ~640-cycle init.
    Reg#(UInt#(16)) cc <- mkReg(0);
    rule count_cycles;
        cc <= cc + 1;
    endrule
    rule watchdog if (cc > 2000);
        if (!saw_reconfig)
            test_failure_with_code(7); // never reconfigured -- config lost/deadlocked
        else
            test_failure_with_code(8); // reconfigured, but no response ever arrived
    endrule

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        // A single datain() call, not a retry loop -- see
        // mkGroupSchedulerSmokeTest above for why: the embedded scheduler's
        // handle_request rule is more urgent than schedule_execute, so
        // continuously redelivering the same request every cycle keeps
        // handle_request re-triggered and starves schedule_execute (and
        // thus reconfig_applied) forever.
        grp.recvs[0].datain(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq0.location, ctr: rq0.ctr,
                requester_port: rq0.requester_port, target_location: rq0.target_location },
            id: rq0.request_id }));
        await(saw_reconfig);
        await(grp.get_port_responses[0].has_port_response());
        action
            let resp <- grp.get_port_responses[0].get_port_response();
            Bool matches_rq0 = (resp matches tagged Tag_Response .r ? r.request.request_id == rq0.request_id : False);
            if (!matches_rq0)
                test_failure_with_code(6);
        endaction
        test_success();
    endseq);
endmodule
