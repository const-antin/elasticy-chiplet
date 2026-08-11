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
