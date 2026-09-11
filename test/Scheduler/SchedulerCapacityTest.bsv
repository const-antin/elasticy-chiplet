package SchedulerCapacityTest;
import Vector::*;
import StmtFSM::*;
import Parameters::*;
import Configs::*;
import Scheduler::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
import GetPut::*;

// Expected diagnostic: SCHEDULER_STREAM_ID_OUT_OF_RANGE. The explicit FAIL
// below proves a high ID was silently accepted if the bounds check is absent.
(* synthesize *)
module mkSchedulerCapacityTest(Empty);
    Location loc = Location { x: 1, y: 0 };
    Scheduler#(10, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: 10, compute_type: ComputeType_IO },
        ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };
    mkAutoFSM(seq
        sched.write_config(cfg, False);
        $display("FAIL: scheduler accepted stream ID outside capacity");
        $finish(1);
    endseq);
endmodule

(* synthesize *)
module mkSchedulerRequestCapacityTest(Empty);
    Location loc = Location { x: 1, y: 0 };
    Scheduler#(10, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    RequestType rq = RequestType {
        request_id: GlobalPortID { sid: StreamID { id: 10, compute_type: ComputeType_IO }, pid: 0 },
        location: loc, target_location: loc, ctr: 0, requester_port: 0 };
    mkAutoFSM(seq
        sched.start();
        sched.put_request(tagged Tag_Request rq);
        $display("FAIL: scheduler accepted request ID outside capacity");
        $finish(1);
    endseq);
endmodule

(* synthesize *)
module mkSchedulerLastSlotTest(Empty);
    Location loc = Location { x: 1, y: 0 };
    Scheduler#(10, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: 9, compute_type: ComputeType_IO },
        ready: True, targets: replicate(tagged Invalid),
        placement: tagged Valid loc, order_index: 0 };
    RequestType rq = RequestType {
        request_id: GlobalPortID { sid: cfg.id, pid: 0 },
        location: loc, target_location: loc, ctr: 0, requester_port: 0 };
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles > 100) begin
            $display("FAIL: valid last scheduler slot stalled");
            $finish(1);
        end
    endrule
    mkAutoFSM(seq
        sched.write_config(cfg, True);
        sched.start();
        action
            let actual <- sched.next_config.get();
            if (actual.id != cfg.id) begin
                $display("FAIL: scheduler delivered wrong config");
                $finish(1);
            end
        endaction
        sched.put_request(tagged Tag_Request rq);
        action
            let actual <- sched.get_delivery();
            if (tpl_2(actual).request_id != rq.request_id) begin
                $display("FAIL: scheduler delivered wrong request");
                $finish(1);
            end
        endaction
        sched.put_done();
        await(sched.is_finished());
        $display("PASS: scheduler slot9 configured, requested and completed");
        $finish(0);
    endseq);
endmodule
endpackage
