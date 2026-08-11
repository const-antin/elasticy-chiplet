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
