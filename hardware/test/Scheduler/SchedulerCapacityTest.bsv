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
    Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)), compute_type: ComputeType_IO },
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
    Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    RequestType rq = RequestType {
        request_id: GlobalPortID { sid: StreamID { id: fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)), compute_type: ComputeType_IO }, pid: 0 },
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
    Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)-1), compute_type: ComputeType_IO },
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
        $display("PASS: scheduler slot%0d configured, requested and completed", valueOf(MAX_STREAM_IDS_PER_TYPE)-1);
        $finish(0);
    endseq);
endmodule
// Load every slot before running: an undersized index/table would alias
// earlier configurations and is caught when those configurations dispatch.
module mkSchedulerAllSlotsCase#(Bool readyAtLoad, Bool ordered, Bool distinctLevels)(Empty);
    Location loc = Location { x: 1, y: 0 };
    Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
    Reg#(UInt#(16)) sid <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    function ReconfigurableIO_3META_Config cfg(UInt#(16) id);
        return ReconfigurableIO_3META_Config {
            io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID { id: id, compute_type: ComputeType_IO },
            ready: False, targets: replicate(tagged Invalid),
            placement: tagged Valid loc, order_index: ordered ? (distinctLevels ? truncate(id) : truncate(id >> 1)) : 0 };
    endfunction
    function RequestChannel request(UInt#(16) id);
        return tagged Tag_Request RequestType {
            request_id: GlobalPortID { sid: cfg(id).id, pid: 0 }, location: loc,
            target_location: loc, ctr: 0, requester_port: 0 };
    endfunction
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles > 2000) begin $display("FAIL: all-slots test stalled"); $finish(1); end
    endrule
    mkAutoFSM(seq
        for (sid <= 0; sid < fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)); sid <= sid + 1)
            sched.write_config(cfg(sid), readyAtLoad);
        sched.start();
        for (sid <= 0; sid < fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)); sid <= sid + 1) seq
            if (!readyAtLoad) sched.put_request(request(sid));
            action
                let actual <- sched.next_config.get();
                if (actual.id != cfg(sid).id || actual.order_index != cfg(sid).order_index
                    || (distinctLevels && zeroExtend(actual.order_index) != sid)) begin
                    $display("FAIL: aliased scheduler config expected=%0d actual=%0d",sid,actual.id.id);
                    $finish(1);
                end
            endaction
            if (readyAtLoad) sched.put_request(request(sid));
            action
                let actual <- sched.get_delivery();
                if (tpl_2(actual).request_id.sid != cfg(sid).id) begin
                    $display("FAIL: wrong scheduler request"); $finish(1);
                end
            endaction
            sched.put_done();
        endseq
        await(sched.is_finished());
        $display("PASS: all %0d scheduler slots distinct and completed",valueOf(MAX_STREAM_IDS_PER_TYPE));
        $finish(0);
    endseq);
endmodule
(* synthesize *)
module mkSchedulerAllSlotsTest(Empty);
    mkSchedulerAllSlotsCase(False, False, False);
endmodule
(* synthesize *)
module mkSchedulerAllReadySlotsTest(Empty);
    mkSchedulerAllSlotsCase(True, False, False);
endmodule
(* synthesize *)
module mkSchedulerAllOrderedSlotsTest(Empty);
    mkSchedulerAllSlotsCase(True, True, False);
endmodule
(* synthesize *)
module mkSchedulerSixteenOrderLevelsTest(Empty);
    mkSchedulerAllSlotsCase(True, True, True);
endmodule
endpackage
